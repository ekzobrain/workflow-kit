# frozen_string_literal: true

module BPMN
  class Gateway < Step

    def execute(execution)
      if converging?
        if is_enabled?(execution)
          return leave(execution)
        else
          execution.wait
        end
      else
        return leave(execution)
      end
    end

    #
    # Algorithm from https://researcher.watson.ibm.com/researcher/files/zurich-hvo/bpm2010-1.pdf
    #
    def is_enabled?(execution)
      filled = []
      empty = []

      incoming.each { |flow| execution.tokens_in.include?(flow.id) ? filled.push(flow) : empty.push(flow) }

      # Filled slots don't need to be searched for tokens
      index = 0
      while (index < filled.length)
        current_flow = filled[index]
        current_flow.source.incoming.each do |incoming_flow|
          filled.push(incoming_flow) unless filled.include?(incoming_flow) || incoming_flow.target == self
        end
        index = index + 1
      end

      # Empty slots need to be searched for tokens
      index = 0
      while (index < empty.length)
        current_flow = empty[index]
        current_flow.source.incoming.each do |incoming_flow|
          empty.push(incoming_flow) unless filled.include?(incoming_flow) || empty.include?(incoming_flow) || incoming_flow.target == self
        end
        index = index + 1
      end

      empty_ids = empty.map { |g| g.id }

      # If there are empty slots with tokens we need to wait
      return false if (empty_ids & execution.parent.tokens).length > 0
      return true
    end
  end

  class ExclusiveGateway < Gateway
    # Each arriving token continues independently through an exclusive merge.
    def execute(execution)
      return execution.end_path if outgoing.empty?

      flow = outgoing_flows(execution).first
      # Keep the token here so the host can report the incident and retry
      # the decision after the variables change. Other paths can still run.
      return execution.wait(reason: "no_matching_sequence_flow") unless flow

      execution.end
      execution.take(flow)
    end

    def outgoing_flows(execution)
      flow = outgoing.find { |candidate| candidate != default && candidate.evaluate(execution) } || default
      Array.wrap(flow)
    end
  end

  class ParallelGateway < Gateway
    # RULE: All flows are taken
  end

  class InclusiveGateway < Gateway
    # RULE: All valid flows are taken
    # NOTE: Camunda 8 only support diverging but not converging inclusive gateways
  end

  class EventBasedGateway < Gateway
    #
    # RULE: when an event created from an event gateway is caught,
    # all other waiting events must be canceled.
    #
    def cancel_waiting_events(winner)
      flow_ids = outgoing.map(&:id)
      winner.parent.waiting_children.each do |candidate|
        next if candidate == winner

        same_activation = if winner.event_gateway_id || candidate.event_gateway_id
          winner.event_gateway_id == candidate.event_gateway_id
        else
          (candidate.tokens_in & flow_ids).any?
        end
        candidate.terminate if same_activation
      end
    end
  end
end
