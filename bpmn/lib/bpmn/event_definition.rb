# frozen_string_literal: true

module BPMN
  class EventDefinition < Element
    def execute(execution)
    end
  end

  # An intra-process "go to": a throw-link event jumps to the catch-link event
  # with the same name in the same scope. The jump itself lives in the event's
  # execute (see IntermediateThrowEvent / IntermediateCatchEvent); the definition
  # only carries the link name.
  class LinkEventDefinition < EventDefinition
    attr_accessor :name

    def initialize(attributes = {})
      super(attributes.except(:name))

      @name = attributes[:name]
    end
  end

  class ConditionalEventDefinition < EventDefinition
    attr_accessor :variable_name, :variable_events, :condition

    def initialize(attributes = {})
      super(attributes.except(:variable_name, :variable_events, :condition))

      @variable_name = moddle[:variable_name] # "var1"
      @variable_events = moddle[:variable_events] # "create, update"
      @condition = moddle[:condition] # var1 = 1
    end
  end

  class EscalationEventDefinition < EventDefinition
    attr_accessor :escalation_ref, :escalation

    def initialize(attributes = {})
      super(attributes.except(:escalation_ref))

      @escalation_ref = attributes[:escalation_ref]
    end

    def execute(execution)
      if execution.step.is_throwing?
        execution.throw_escalation(escalation_name)
      else
        execution.escalation_names.push escalation_name
      end
    end

    def escalation_id
      escalation&.id
    end

    def escalation_name
      escalation&.name
    end
  end

  class ErrorEventDefinition < EventDefinition
    attr_accessor :error_ref, :error
    attr_accessor :error_code_variable, :error_message_variable

    def initialize(attributes = {})
      super(attributes.except(:error_ref, :error_code_variable, :error_message_variable))

      @error_ref = attributes[:error_ref]
      @error_code_variable = attributes[:error_code_variable]
      @error_message_variable = attributes[:error_message_variable]
    end

    def resolve_error!(definitions, event, executable:)
      if error_ref
        @error = definitions.error_by_id(error_ref)
        raise InvalidDefinitionError, "Event #{event.id.inspect} references unknown error #{error_ref.inspect}" unless error
      end
      if executable && event.is_throwing? && error_code.nil?
        raise InvalidDefinitionError, "Throwing error event #{event.id.inspect} requires an error with an errorCode"
      end
    end

    def execute(execution)
      if execution.step.is_throwing?
        execution.throw_error(error_code)
      else
        execution.error_names.push error_name
      end
    end

    def error_id
      error&.id
    end

    def error_name
      error&.name
    end

    def error_code
      error&.error_code
    end
  end

  class MessageEventDefinition < EventDefinition
    attr_accessor :message_ref, :message

    def initialize(attributes = {})
      super(attributes.except(:message_ref))

      @message_ref = attributes[:message_ref]
    end

    def execute(execution)
      if execution.step.is_throwing?
        # A host may take ownership of publication (for example to buffer it).
        # A handled throw has exactly one delivery path.
        return if BPMN.config.message_publisher&.call(execution, message)

        execution.throw_message(message_name)
      else
        execution.message_names.push message_name
      end
    end

    def message_id
      message&.id
    end

    def message_name
      message&.name
    end
  end

  class SignalEventDefinition < EventDefinition
    attr_accessor :signal_ref, :signal

    def initialize(attributes = {})
      super(attributes.except(:signal_ref))

      @signal_ref = attributes[:signal_ref]
    end

    # A signal is a broadcast: a throw notifies a listener so the host runtime can
    # deliver it to every waiting catcher (across all instances). Catching is just
    # waiting (handled by IntermediateCatchEvent / BoundaryEvent).
    def execute(execution)
      execution.throw_signal(signal_name) if execution.step.is_throwing?
    end

    def signal_id
      signal&.id
    end

    def signal_name
      signal&.name
    end
  end

  class TerminateEventDefinition < EventDefinition

    def execute(execution)
      scope = execution.parent
      return unless scope

      execution.end
      if scope.parent
        # A terminate end finishes the embedded scope and takes its outgoing
        # flow. Interrupt its other tokens before evaluating output mappings.
        scope.children.each { |child| child.terminate unless child.ended? }
        scope.has_ended(execution)
      else
        scope.terminate
      end
    end
  end

  class TimerEventDefinition < EventDefinition
    attr_accessor :time_date, :time_duration_type, :time_duration, :time_cycle

    def initialize(attributes = {})
      super(attributes.except(:time_date, :time_duration, :time_cycle))

      @time_date = attributes[:time_date]
      @time_duration_type = attributes[:time_duration_type]
      @time_duration = attributes[:time_duration]
      @time_cycle = attributes[:time_cycle]
    end

    def execute(execution)
      if execution.step.is_catching?
        execution.timer_expires_at = time_due
      end
    end

    # The next time this timer is due, computed from now: an absolute date
    # (timeDate), a relative duration (timeDuration), or the next tick of a cycle
    # (timeCycle). Public so the host runtime can schedule timer start events and
    # reschedule recurring ones.
    def time_due
      if time_date
        Time.zone.parse(time_date)
      elsif time_duration
        Time.zone.now + ActiveSupport::Duration.parse(time_duration)
      elsif time_cycle
        next_cycle(time_cycle)
      end
    end

    # Whether the timer repeats (timeCycle) and should be rescheduled after firing.
    def recurring?
      time_cycle.present?
    end

    private

    # timeCycle is either an ISO 8601 repeating interval (`R[n]/[start/]<duration>`)
    # or a cron expression. (Repeat counts like R5 are treated as unbounded.)
    def next_cycle(expression)
      if expression.start_with?("R")
        Time.zone.now + ActiveSupport::Duration.parse(expression.split("/").last)
      else
        Fugit::Cron.parse(expression)&.next_time(Time.zone.now)&.to_t
      end
    end
  end
end
