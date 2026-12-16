# frozen_string_literal: true

module BPMN
  class Execution
    NO_RESULT = Object.new.freeze
    private_constant :NO_RESULT

    attr_accessor :id, :status, :started_at, :ended_at, :variables, :local_variables, :tokens_in, :tokens_out, :start_event_id, :timer_expires_at, :message_names, :error_names, :escalation_names, :condition
    attr_accessor :step, :parent, :children, :context, :attached_to_id
    attr_accessor :multi_instance_instance, :multi_instance_index, :multi_instance_items
    attr_accessor :wait_reason, :event_gateway_id

    delegate :print, to: :printer

    def self.start(context:, process:, variables: {}, start_event_id: nil, parent: nil)
      Execution.new(context: context, step: process, variables: variables, start_event_id: start_event_id, parent: parent).tap do |execution|
        context.executions.push execution
        execution.start
      end
    end

    def self.deserialize(json, context:)
      if json.is_a?(String)
        attributes = JSON.parse(json)
      else
        attributes = json
      end
      Execution.from_json(attributes, context: context)
    end

    # Variables are stored with FEEL.serialize so that FEEL values (dates,
    # times, durations...) keep their types when the execution is restored.
    SERIALIZED_ATTRIBUTES = %w[variables local_variables multi_instance_items].freeze
    # Callers of older engines have to copy the entire snapshot before restore.
    PRESERVES_SNAPSHOT = true

    def self.from_json(snapshot, context:)
      step_id = snapshot["step_id"]
      step = snapshot["step_type"] == "Process" ? context.process_by_id(step_id) : context.element_by_id(step_id)
      # FEEL restores a fresh value tree. Copy only the other attributes here,
      # and visit each child once when building its own execution.
      attributes = {}
      snapshot.each do |name, value|
        next if name == "step_id" || name == "step_type" || name == "children"

        if SERIALIZED_ATTRIBUTES.include?(name)
          value = value.deep_dup unless defined?(FEEL::Serialization::COPIES_STRINGS)
          attributes[name] = FEEL.deserialize(value)
        else
          attributes[name] = value.deep_dup
        end
      end
      attributes[:step] = step
      attributes[:context] = context
      child_attributes = snapshot["children"]
      Execution.new(attributes).tap do |execution|
        # Older engines ran input mappings before the body had an item.
        # Do not let these stale inputs shadow the parent on the next iteration.
        execution.local_variables.clear if execution.multi_instance_body? && !execution.ended?
        execution.children = child_attributes.map do |ca|
          Execution.from_json(ca, context: context).tap { |child| child.parent = execution }
        end if child_attributes
      end
    end

    def gen_uid
      rand(36**8).to_s(36)
    end

    def initialize(attributes={})
      attributes.each do |k, v|
        send("#{k}=", v)
      end
      @id ||= gen_uid
      @status ||= "activated"
      @variables = @variables&.with_indifferent_access || {}.with_indifferent_access
      # Input-mapped variables — local to this scope, never propagated up.
      @local_variables = @local_variables&.with_indifferent_access || {}.with_indifferent_access
      @tokens_in ||= []
      @tokens_out ||= []
      @message_names ||= []
      @error_names ||= []
      @escalation_names ||= []
      @children ||= []
    end

    def started?
      started_at.present?
    end

    def ended?
      ended_at.present?
    end

    def activated?
      status == "activated"
    end

    def waiting?
      status == "waiting"
    end

    def completed?
      status == "completed"
    end

    def terminated?
      status == "terminated"
    end

    def execute_steps(steps)
      steps.each { |step| execute_step(step) }
    end

    def execute_step(step, attached_to: nil, sequence_flow: nil, event_gateway_id: nil)
      # A blocked exclusive decision belongs to its incoming token. A second
      # arrival must make its own decision even while the first is waiting.
      unless step.is_a?(ExclusiveGateway) || event_gateway_id
        child_execution = children.find { |child| child.step.id == step.id && !child.ended? }
      end
      unless child_execution
        child_execution = Execution.new(context: context, step: step, parent: self, attached_to_id: attached_to&.id, event_gateway_id: event_gateway_id)
        children.push(child_execution)
      end
      child_execution.tokens_in += [sequence_flow.id] if sequence_flow
      child_execution.start
    end

    def invoke_listeners(type, sequence_flow = nil)
      context.listeners.each { |listener| listener[type].call(self, sequence_flow) if listener[type] }
    end

    def start
      @status = "started"
      @started_at = Time.zone.now
      map_input_variables unless multi_instance_body?
      context.notify_listener(:execution_started, execution: self)
      # Start boundary events attached to this step. Hosts are activities and
      # sub-processes / call activities; other steps simply have no attachments.
      step.attachments.each { |attachment| parent.execute_step(attachment, attached_to: self) } if parent && step.respond_to?(:attachments)
      if multi_instance_body?
        start_multi_instance
      else
        continue
      end
    end

    def continue
      step.execute(self)
    end

    # --- Multi-instance --------------------------------------------------------

    # This execution is the multi-instance "body" — it spawns and tracks the
    # per-item instances rather than running the step itself.
    def multi_instance_body?
      step.respond_to?(:multi_instance?) && step.multi_instance? && !multi_instance_instance
    end

    def multi_instance_instances
      children.select(&:multi_instance_instance)
    end

    def start_multi_instance
      items = Array.wrap(evaluate_expression(step.input_collection_expression))
      collection = step.multi_instance.output_collection
      variables[collection] = [] if collection.present?

      if items.empty?
        step.leave(self)
      elsif step.multi_instance.sequential?
        @multi_instance_items = items
        build_multi_instance(items.first, 0).start
      else
        # A subprocess can reach its end synchronously. Its body must already
        # know about the other instances before the first one can finish.
        instances = items.map.with_index { |item, index| build_multi_instance(item, index) }
        instances.each { |instance| instance.start unless instance.ended? }
      end
    end

    def build_multi_instance(item, index)
      instance = Execution.new(context: context, step: step, parent: self, multi_instance_instance: true, multi_instance_index: index)
      # The loop's input element is a LOCAL variable of the instance (like an input
      # mapping) — visible to the instance, not propagated up.
      instance.local_variables[step.multi_instance.input_element] = item if step.multi_instance.input_element.present?
      children.push(instance)
      instance
    end

    # Called (via has_ended) when one of the body's instances completes.
    def advance_multi_instance(instance)
      collect_output(instance) if step.multi_instance.output_collection.present?
      if multi_instance_complete?
        step.leave(self)
      elsif step.multi_instance.sequential?
        next_index = multi_instance_instances.length
        build_multi_instance(@multi_instance_items[next_index], next_index).start
      end
    end

    def multi_instance_complete?
      if step.multi_instance.sequential?
        multi_instance_instances.count(&:ended?) == @multi_instance_items.length
      else
        multi_instance_instances.all?(&:ended?)
      end
    end

    # Read each output before another iteration can change its inputs. Keep
    # the original positions even when parallel work finishes out of order.
    def collect_output(instance)
      collection = step.multi_instance.output_collection
      if variables.key?(collection)
        variables[collection][instance.multi_instance_index] = instance.evaluate_expression(step.output_element_expression)
      else
        # Older snapshots deferred the whole collection until the last item.
        variables[collection] = multi_instance_instances.map do |item|
          item.evaluate_expression(step.output_element_expression) if item.ended?
        end
      end
    end

    def iteration_variable?(name)
      multi_instance_instance && (name == "loopCounter" || name == step.output_element_expression&.variable_name)
    end

    def wait(reason: nil)
      @wait_reason = reason
      @status = "waiting"
      context.notify_listener(:execution_waited, execution: self)
    end

    def terminate
      @status = "terminated"
      self.end
    end

    def end(notify_parent = false)
      @wait_reason = nil
      @status = "completed" unless status == "terminated"
      propagate_variables
      @ended_at = Time.zone.now
      context.notify_listener(:execution_ended, execution: self)
      children.each { |child| child.terminate unless child.ended? }
      parent.children.each { |child| child.terminate if child.attached_to == self && child.waiting? } if parent
      parent.has_ended(self) if parent && notify_parent
    end

    # A normal or implicit end consumes one path. A fork may still have siblings to
    # start even when every child currently in the scope has already ended.
    def end_path
      self.end
      parent.has_ended(self) if parent && !parent.ended? && parent.children.all?(&:path_ended?)
    end

    def path_ended?
      ended? && !@pending_outgoing
    end

    def take_all(sequence_flows)
      sequence_flows.each_with_index do |sequence_flow, index|
        break if parent.ended?
        @pending_outgoing = index + 1 < sequence_flows.size
        take(sequence_flow)
      end
    ensure
      @pending_outgoing = false
    end

    def take(sequence_flow)
      to_step = sequence_flow.target
      tokens_out.push sequence_flow.id
      tokens_out.uniq!
      context.notify_listener(:flow_taken, execution: self, sequence_flow: sequence_flow)
      gateway_id = id if step.is_a?(EventBasedGateway)
      parent.execute_step(to_step, sequence_flow: sequence_flow, event_gateway_id: gateway_id)
    end

    def signal(result = NO_RESULT)
      raise ExecutionError.new("Cannot signal a step execution that has ended.") if ended?
      @variables.merge!(result_to_variables(result)) unless result.equal?(NO_RESULT)
      # For snapshots created before event_gateway_id, the incoming flow
      # still identifies the gateway that opened the waiting catches.
      event_flow = step.incoming.find { |flow| flow.source.is_a?(EventBasedGateway) && tokens_in.include?(flow.id) }
      event_flow.source.cancel_waiting_events(self) if event_flow
      step.signal(self)
    end

    def throw_message(message_name, variables: {})
      # An event throws in its enclosing scope. Direct calls on a process or
      # subprocess execution already address that scope.
      scope = step.is_a?(BPMN::Event) && step.is_throwing? ? parent : self
      scope.waiting_children.each do |child|
        step = child.step
        if (step.is_a?(BPMN::ReceiveTask) && step.message.name == message_name) ||
           (step.is_a?(BPMN::Event) && step.message_event_definitions.any? { |definition| definition.message_name == message_name })
          child.signal(variables)
          break
        end
      end
      context.notify_listener(:message_thrown, execution: self, message_name: message_name)
    end

    # A signal is a 1:N broadcast across all instances, so (unlike throw_message)
    # this does NOT signal locally — it only notifies the host runtime, which
    # delivers it to every waiting catcher.
    def throw_signal(signal_name, variables: {})
      context.notify_listener(:signal_thrown, execution: self, signal_name: signal_name, variables: variables)
    end

    # Throw on the failing execution, so a parallel sibling cannot catch its
    # error. Return the selected execution, or nil for an unhandled error.
    def throw_error(error_code, variables: {})
      boundary = error_boundary(error_code)
      boundary&.signal(variables)
      context.notify_listener(:error_thrown, execution: self, error_code: error_code)
      boundary
    end

    def throw_escalation(escalation_name, variables: {})
      boundary =
        catching_boundary { |step| step.escalation_event_definitions.any? { |ed| ed.escalation_name == escalation_name } } ||
        catching_boundary { |step| step.escalation_event_definitions.any? { |ed| ed.escalation_name.nil? } }
      boundary&.signal(variables)
      context.notify_listener(:escalation_thrown, execution: self, escalation_name: escalation_name)
    end

    # Finds the nearest enclosing boundary event matching the block, bubbling up
    # the scope chain: first a boundary in this scope's own waiting children, then
    # — out through each enclosing scope — a boundary attached to the scope we
    # came from (so an escalation raised inside a sub-process is caught by a
    # boundary on that sub-process). nil if uncaught.
    def catching_boundary(&matches)
      scope = self
      host = nil
      loop do
        boundary = scope.waiting_children.find do |child|
          child.step.is_a?(BPMN::BoundaryEvent) && (host.nil? || child.attached_to == host) && matches.call(child.step)
        end
        return boundary if boundary
        return nil if scope.parent.nil?

        host = scope
        scope = scope.parent
      end
    end

    def timer_expired?
      waiting? && timer_expires_at.present? && Time.zone.now > timer_expires_at
    end

    def check_expired_timers
      if timer_expired?
        signal
      else
        children.each { |child| child.check_expired_timers }
      end
    end

    def next_timer_expires_at
      times = []
      times << timer_expires_at if waiting? && timer_expires_at
      children.each { |child| child_time = child.next_timer_expires_at; times << child_time if child_time }
      times.min
    end

    def evaluate_condition(condition)
      evaluate_expression(condition) == true
    end

    # Variables visible in this execution's scope: the merge of all ancestor
    # scopes down to this one, with closer (inner) scopes shadowing farther
    # (outer) ones. This gives proper downward visibility — a variable created in
    # an outer scope is visible in nested scopes (sub-processes, multi-instance
    # instances), matching Zeebe.
    def scope_variables
      base = parent ? parent.scope_variables : {}.with_indifferent_access
      if multi_instance_instance
        # Derive engine locals even for restored instances. Keep them out
        # of the explicit inputs handed to forms and connectors.
        output = step.output_element_expression&.variable_name
        base[output] = nil if output
        base["loopCounter"] = multi_instance_index + 1
      end
      # Visible to expressions: ancestors, then this scope's input-mapped locals,
      # then its result variables (closer/newer shadows). Only `variables`
      # propagates up on completion; `local_variables` stays local.
      base.merge(local_variables).merge(variables)
    end

    # A dynamic call target belongs to this execution. The engine and the
    # host resolving an external call must see the same result.
    def called_process_id
      return @called_process_id if defined?(@called_process_id)
      @called_process_id = evaluate_expression(step.process_id_expression)
    end

    # Evaluates an attribute value: a BPMN::Expression (compiled when the
    # definition was read), or a text ("=..." for a FEEL expression).
    def evaluate_expression(expression, variables: scope_variables)
      expression = Expression.compile(expression) unless expression.nil? || expression.is_a?(Expression)
      expression&.evaluate(variables)
    end

    def run_automated_tasks
      waiting_automated_tasks.each { |child| child.run }
    end

    def run
      return unless step.is_automated?

      result = step.run(self)
      signal(result)
    end

    def call(process)
      execute_step(process, attached_to: self)
    end

    #
    # Called by the child step executors when they have ended
    #
    def has_ended(child)
      return advance_multi_instance(child) if multi_instance_body?
      # A multi-instance instance completes inward: it notifies its body and does
      # not take the activity's outgoing flows (the body owns those).
      return self.end(true) if multi_instance_instance

      if step.is_a?(BPMN::SubProcess) || step.is_a?(BPMN::CallActivity)
        step.leave(self)
      else
        self.end(true)
      end
    end

    def attached_to
      @attached_to ||= parent.children.find { |child| child.id == attached_to_id } if parent
    end

    def child_by_step_id(id)
      children.reverse.find { |child| child.step.id == id }
    end

    def children_by_step_id(id)
      children.select { |child| child.step.id == id }
    end

    def waiting_children
      children.filter { |child| child.waiting? }
    end

    def waiting_tasks
      waiting_children.select { |child| child.step.is_a?(BPMN::Task) }
    end

    def waiting_automated_tasks
      waiting_tasks.select { |child| child.step.is_automated? }
    end

    def tokens(active_tokens = [])
      children.each do |child|
        active_tokens = active_tokens + child.tokens_out
        active_tokens = active_tokens - child.tokens_in if child.ended?
        active_tokens = active_tokens + child.tokens(active_tokens)
      end
      active_tokens.uniq
    end

    def serialize(...)
      to_json(...)
    end

    def as_json(_options = {})
      {
        id: id,
        step_id: step&.id,
        step_type: step&.class&.name&.demodulize,
        attached_to_id: attached_to_id,
        event_gateway_id: event_gateway_id,
        status: status,
        wait_reason: wait_reason,
        started_at: started_at,
        ended_at: ended_at,
        variables: FEEL.serialize(variables),
        local_variables: FEEL.serialize(local_variables),
        tokens_in: tokens_in,
        tokens_out: tokens_out,
        message_names: message_names,
        error_names: error_names,
        escalation_names: escalation_names,
        timer_expires_at: timer_expires_at,
        condition: condition,
        multi_instance_instance: multi_instance_instance,
        multi_instance_index: multi_instance_index,
        multi_instance_items: multi_instance_items && FEEL.serialize(multi_instance_items),
        children: children.map { |child| child.as_json },
      }.transform_values(&:presence).compact
    end

    def inspect
      parts = ["#<Execution @id=#{id.inspect}"]
      parts << "@step_type=#{step&.class&.name&.demodulize}" if step
      parts << "@step_id=#{step.id.inspect}" if step
      parts << "@status=#{status.inspect}" if status
      parts << "@started_at=#{started_at.inspect}" if started_at
      parts << "@ended_at=#{ended_at.inspect}" if ended_at
      parts << "@attached_to_id=#{attached_to_id.inspect}" if attached_to_id
      parts << "@variables=#{variables.inspect}" if variables.present?
      # parts << "@tokens_in=#{tokens_in.inspect}" if tokens_in.present?
      # parts << "@tokens_out=#{tokens_out.inspect}" if tokens_out.present?
      parts << "@message_names=#{message_names.inspect}" if message_names.present?
      parts << "@error_names=#{error_names.inspect}" if error_names.present?
      parts << "@escalation_names=#{escalation_names.inspect}" if escalation_names.present?
      parts << "@timer_expires_at=#{timer_expires_at.inspect}" if timer_expires_at
      parts << "@condition=#{condition.inspect}" if condition
      parts << "@children=#{children.inspect}" if children.present?
      parts.join(" ") + ">"
    end

    private

    def error_boundary(code)
      return if ended?

      host = self
      unless parent
        # A caller addressing the root can only identify a task implicitly
        # when there is a single waiting activity.
        active = waiting_children.reject { |child| child.step.is_a?(BoundaryEvent) }
        return unless active.one?
        host = active.first
      end

      while (scope = host.parent)
        catch_all = nil
        scope.children.each do |child|
          next unless child.attached_to_id == host.id && child.waiting? && child.step.is_a?(BoundaryEvent)

          child.step.error_event_definitions.each do |definition|
            if definition.error_code.nil?
              catch_all ||= child
            elsif definition.error_code == code
              return child
            end
          end
        end
        # A local catch-all wins over a specific code on an enclosing scope.
        return catch_all if catch_all
        host = scope
      end
    end

    def map_input_variables
      expression = step&.input_mappings_expression
      return unless expression

      # Input mappings are compiled (at parse time) into a single FEEL context
      # (dotted targets nest, later entries can reference earlier ones) and just
      # evaluated here. They create LOCAL variables (visible to the activity and
      # its children, e.g. a multi-instance loop element) that do NOT propagate up.
      mapped = evaluate_expression(expression)
      local_variables.deep_merge!(mapped) if mapped.is_a?(Hash)
    end

    def propagate_variables
      return unless parent

      # The body owns only the collection. Its inner activities have
      # already evaluated their mappings once each.
      if multi_instance_body?
        collection = step.multi_instance.output_collection
        parent_variables_for(collection)[collection] = variables[collection] if collection.present? && completed?
        return
      end

      if step.nil? || step.propagate_unmapped_variables?
        variables.each_pair do |name, value|
          parent_variables_for(name)[name] = value unless local_variable?(name)
        end
      end

      return unless step&.output_mappings_expression

      mapped = evaluate_expression(step.output_mappings_expression)
      return unless mapped.is_a?(Hash)

      mapped.each_pair do |name, value|
        target = multi_instance_instance && local_variable?(name) ? variables : parent_variables_for(name)
        target.deep_merge!(name => value)
      end
    end

    def local_variable?(name)
      local_variables.key?(name) || iteration_variable?(name)
    end

    # A child writes through embedded subprocesses until a scope owns the name.
    # An iteration exports directly to the scope enclosing the loop.
    def parent_variables_for(name)
      scope = multi_instance_instance ? parent.parent : parent
      while scope.step.is_a?(SubProcess) && scope.parent
        return scope.variables if scope.variables.key?(name) || scope.iteration_variable?(name)
        return scope.local_variables if scope.local_variables.key?(name)

        scope = scope.parent
      end
      scope.variables
    end

    def result_to_variables(result)
      if step.respond_to?(:result_variable) && step.result_variable
        { step.result_variable => result }
      elsif result.is_a?(Hash)
        result
      elsif result.present?
        { step.id.underscore => result }
      else
        {}
      end
    end

    def printer
      @printer ||= ExecutionPrinter.new(self)
    end
  end

  class ExecutionError < StandardError
    attr_reader :execution

    def initialize(msg, execution: nil)
      @execution = execution
      super(msg)
    end
  end

  class ExecutionPrinter
    attr_accessor :execution

    def initialize(execution)
      @execution = execution
    end

    def print
      puts
      puts "#{execution.step.id} #{execution.status} * #{execution.tokens.join(', ')}"
      print_variables unless execution.variables.empty?
      print_children
      puts
    end

    def print_children
      puts
      execution.children.each_with_index do |child, index|
        print_child(child, index)
      end
    end

    def print_child(child, index)
      vars = child.variables.empty? ? '' : JSON.pretty_generate(child.variables, { indent: '', object_nl: ' ' })
      name = child.step.name.present? ? " <#{child.step.name}>" : ""

      str = "#{index} #{child.step.class.name.demodulize} #{child.step.id}#{name}: #{child.status} #{vars}".strip
      str = "#{str} * in: #{child.tokens_in.join(', ')}" if child.tokens_in.present?
      str = "#{str} * out: #{child.tokens_out.join(', ')}" if child.tokens_out.present?
      puts str

      child.children.each_with_index do |grandchild, grandindex|
        print_child(grandchild, "#{index}.#{grandindex}")
      end
    end

    def print_variables
      puts
      puts JSON.pretty_generate(execution.variables)
    end
  end
end
