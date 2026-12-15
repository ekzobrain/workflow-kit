# frozen_string_literal: true

module BPMN
  class Process < Step
    attr_accessor :is_executable

    attr_accessor :start_events, :end_events, :intermediate_catch_events, :intermediate_throw_events, :boundary_events
    attr_accessor :tasks, :user_tasks, :service_tasks, :script_tasks, :send_tasks, :receive_tasks, :manual_tasks, :business_rule_tasks, :call_activities
    attr_accessor :sub_processes, :ad_hoc_sub_processes
    attr_accessor :sequence_flows, :message_flows, :associations, :data_associations, :data_inputs, :data_outputs
    attr_accessor :data_objects, :data_stores, :data_stores_references
    attr_accessor :gateways, :exclusive_gateways, :parallel_gateways, :inclusive_gateways, :event_based_gateways, :complex_gateways

    attr_accessor :parent

    def initialize(attributes = {})
      super(attributes.slice(:id, :name, :extension_elements, :incoming, :outgoing, :default, :multi_instance_loop_characteristics))

      @is_executable = attributes[:is_executable] == ("true" || true)

      @start_events = Array.wrap(attributes[:start_event]).map { |se| StartEvent.new(se) }
      @end_events = Array.wrap(attributes[:end_event]).map { |ee| EndEvent.new(ee) }
      @intermediate_catch_events = Array.wrap(attributes[:intermediate_catch_event]).map { |ice| IntermediateCatchEvent.new(ice) }
      @intermediate_throw_events = Array.wrap(attributes[:intermediate_throw_event]).map { |ite| IntermediateThrowEvent.new(ite) }
      @boundary_events = Array.wrap(attributes[:boundary_event]).map { |be| BoundaryEvent.new(be) }
      @tasks = Array.wrap(attributes[:task]).map { |t| Task.new(t) }
      @receive_tasks = Array.wrap(attributes[:receive_task]).map { |task| ReceiveTask.new(task) }
      @user_tasks = Array.wrap(attributes[:user_task]).map { |ut| UserTask.new(ut) }
      @service_tasks = Array.wrap(attributes[:service_task]).map { |st| ServiceTask.new(st) }
      @script_tasks = Array.wrap(attributes[:script_task]).map { |st| ScriptTask.new(st) }
      @business_rule_tasks = Array.wrap(attributes[:business_rule_task]).map { |brt| BusinessRuleTask.new(brt) }
      @call_activities = Array.wrap(attributes[:call_activity]).map { |ca| CallActivity.new(ca) }
      @sub_processes = Array.wrap(attributes[:sub_process]).map { |sp| SubProcess.new(sp) }
      @ad_hoc_sub_processes = Array.wrap(attributes[:ad_hoc_sub_process]).map { |ahsp| AdHocSubProcess.new(ahsp) }
      @exclusive_gateways = Array.wrap(attributes[:exclusive_gateway]).map { |eg| ExclusiveGateway.new(eg) }
      @parallel_gateways = Array.wrap(attributes[:parallel_gateway]).map { |pg| ParallelGateway.new(pg) }
      @inclusive_gateways = Array.wrap(attributes[:inclusive_gateway]).map { |ig| InclusiveGateway.new(ig) }
      @event_based_gateways = Array.wrap(attributes[:event_based_gateway]).map { |ebg| EventBasedGateway.new(ebg) }
      @sequence_flows = Array.wrap(attributes[:sequence_flow]).map { |sf| SequenceFlow.new(sf) }
    end

    def elements
      @elements ||= {}.tap do |elements|
        elements.merge!(start_events.index_by(&:id))
        elements.merge!(end_events.index_by(&:id))
        elements.merge!(intermediate_catch_events.index_by(&:id))
        elements.merge!(intermediate_throw_events.index_by(&:id))
        elements.merge!(boundary_events.index_by(&:id))
        elements.merge!(tasks.index_by(&:id))
        elements.merge!(receive_tasks.index_by(&:id))
        elements.merge!(user_tasks.index_by(&:id))
        elements.merge!(service_tasks.index_by(&:id))
        elements.merge!(script_tasks.index_by(&:id))
        elements.merge!(business_rule_tasks.index_by(&:id))
        elements.merge!(call_activities.index_by(&:id))
        elements.merge!(sub_processes.index_by(&:id))
        elements.merge!(ad_hoc_sub_processes.index_by(&:id))
        elements.merge!(exclusive_gateways.index_by(&:id))
        elements.merge!(parallel_gateways.index_by(&:id))
        elements.merge!(inclusive_gateways.index_by(&:id))
        elements.merge!(event_based_gateways.index_by(&:id))
        elements.merge!(sequence_flows.index_by(&:id))
      end
    end

    def wire_references(definitions, executable: is_executable)
      elements.values.each do |element|
        if element.is_a?(Step)
          element.incoming = element.incoming.map { |id| element_by_id(id) }
          element.outgoing = element.outgoing.map { |id| element_by_id(id) }

          if element.is_a?(Event)

            element.event_definitions.each do |event_definition|
              if event_definition.is_a?(MessageEventDefinition)
                event_definition.message = definitions.message_by_id(event_definition.message_ref)
              elsif event_definition.is_a?(SignalEventDefinition)
                event_definition.signal = definitions.signal_by_id(event_definition.signal_ref)
              elsif event_definition.is_a?(ErrorEventDefinition)
                event_definition.resolve_error!(definitions, element, executable: executable)
              elsif event_definition.is_a?(EscalationEventDefinition)
                event_definition.escalation = definitions.escalation_by_id(event_definition.escalation_ref)
              end
            end

            if element.is_a?(BoundaryEvent)
              host_element = element_by_id(element.attached_to_ref)
              raise InvalidDefinitionError, "boundary event #{element.id.inspect} is attached to #{element.attached_to_ref.inspect}, which is not an element of its scope" if host_element.nil?

              host_element.attachments << element
              element.attached_to = host_element
            end

          end

          if element.is_a?(ReceiveTask)
            element.message = definitions.message_by_id(element.message_ref)
            raise InvalidDefinitionError, "receive task #{element.id.inspect} references an unknown message #{element.message_ref.inspect}" unless element.message
          end

          if element.is_a?(Gateway)
            element.default = element_by_id(element.default_ref)
          end

          if element.is_a?(SubProcess)
            element.wire_references(definitions, executable: executable)
          end

        elsif element.is_a?(SequenceFlow)
          element.source = element_by_id(element.source_ref)
          element.target = element_by_id(element.target_ref)
        end

        # Not handled participant process ref
      end
    end

    def element_by_id(id)
      return elements[id] if elements.key?(id)

      # Recurse into sub-processes so a nested element can be resolved by id (e.g.
      # restoring an execution parked on a step inside a sub-process).
      (sub_processes + ad_hoc_sub_processes).each do |sub_process|
        found = sub_process.element_by_id(id)
        return found if found
      end
      nil
    end

    # Compiles the expressions of the process and of all its elements (nested
    # sub-processes included).
    def compile_expressions(mode = :both)
      super
      elements.each_value { |element| element.compile_expressions(mode) }
    end

    def elements_by_type(type)
      elements.select { |e| e.class == type }
    end

    def default_start_event
      start_events.find { |se| se.event_definitions.empty? }
    end

    # BPMN 2.0.2 sections 10.5.2 and 10.5.3 apply at each nesting level.
    # Check on deployment so older definitions can still be restored and run.
    def validate_start_and_end_events!
      if start_events.any? && end_events.empty?
        raise InvalidDefinitionError, "Process scope #{id.inspect} has a start event but no end event"
      elsif end_events.any? && start_events.empty?
        raise InvalidDefinitionError, "Process scope #{id.inspect} has an end event but no start event"
      end
      (sub_processes + ad_hoc_sub_processes).each(&:validate_start_and_end_events!)
    end

    def execute(execution)
      start_event = execution.start_event_id ? element_by_id(execution.start_event_id) : default_start_event
      raise ExecutionError.new("Process must have at least one start event.") if start_event.blank?
      execution.execute_step(start_event)
    end

    def inspect
      parts = ["#<#{self.class.name.gsub(/BPMN::/, "")} @id=#{id.inspect} @name=#{name.inspect} @is_executable=#{is_executable.inspect}"]
      parts << "@parent=#{parent.inspect}" if parent
      event_attrs = (start_events + intermediate_catch_events + intermediate_throw_events + boundary_events + end_events).compact
      parts << "@events=#{event_attrs.inspect}" unless event_attrs.blank?
      activity_attrs = (tasks + receive_tasks + user_tasks + service_tasks + script_tasks + business_rule_tasks + call_activities).compact
      parts << "@activities=#{activity_attrs.inspect}" unless activity_attrs.blank?
      gateway_attrs = (exclusive_gateways + parallel_gateways + inclusive_gateways + event_based_gateways).compact
      parts << "@gateways=#{gateway_attrs.inspect}" unless gateway_attrs.blank?
      sub_process_attrs = (sub_processes + ad_hoc_sub_processes).compact
      parts << "@sub_processes=#{sub_process_attrs.inspect}" unless sub_process_attrs.blank?
      parts << "@sequence_flows=#{sequence_flows.inspect}" unless sequence_flows.blank?
      parts.join(" ") + ">"
    end
  end

  class SubProcess < Process
    attr_accessor :triggered_by_event

    def initialize(attributes = {})
      super(attributes.except(:triggered_by_event))

      @is_executable = false
      @triggered_by_event = attributes[:triggered_by_event]
    end

    def execution_ended(execution)
      leave(execution)
    end

    # Older snapshots can still hold child results here until the subprocess
    # ends. Its output mappings export locals independently of those writes.
    def propagate_unmapped_variables?
      !multi_instance? || super
    end
  end

  class AdHocSubProcess < SubProcess

  end

  class CallActivity < Activity
    def process_id_expression
      expression("zeebe:calledElement processId", extension_elements&.called_element&.process_id)
    end

    def execute(execution)
      process_id = execution.called_process_id
      execution.wait

      process = execution.context.process_by_id(process_id) if process_id
      execution.execute_step(process.default_start_event) if process
    end

    # Completes the call activity when its called instance finishes (the called
    # process runs as a separate instance, signaled back externally).
    def signal(execution)
      leave(execution)
    end

    # The called instance's variables are signaled in full; propagateAllChildVariables
    # decides whether they all merge into the parent or only the output mappings do.
    def propagate_unmapped_variables?
      extension_elements&.called_element&.propagate_all_child_variables == true
    end
  end
end
