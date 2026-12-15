# frozen_string_literal: true

module BPMN
  class Step < Element
    attr_accessor :incoming, :outgoing, :default, :default_ref, :multi_instance, :attachments

    def initialize(attributes = {})
      super(attributes.except(:incoming, :outgoing, :default, :multi_instance_loop_characteristics))

      @incoming = Array.wrap(attributes[:incoming]) || []
      @outgoing = Array.wrap(attributes[:outgoing]) || []
      @default_ref = attributes[:default]
      @multi_instance = MultiInstance.from(attributes) if attributes.key?(:multi_instance_loop_characteristics)
      # Boundary events attached to this step (wired at parse). On Step (not just
      # Activity) so sub-processes can host boundary events too.
      @attachments = []
    end

    def multi_instance?
      !multi_instance.nil?
    end

    def diverging?
      outgoing.length > 1
    end

    def converging?
      incoming.length > 1
    end

    def leave(execution)
      # A multi-instance instance completes inward — it notifies its body
      # instead of taking the activity's outgoing flows (the body takes them once
      # all instances are done).
      return execution.end(true) if execution.multi_instance_instance
      return execution.end_path if outgoing.empty?

      execution.end(false)
      execution.take_all(outgoing_flows(execution))
    end

    def outgoing_flows(execution)
      flows = []
      outgoing.each do |flow|
        result = flow.evaluate(execution) unless default&.id == flow.id
        flows.push flow if result
      end
      flows = [default] if flows.empty? && default
      return flows
    end

    def input_mappings
      extension_elements&.io_mapping&.inputs || []
    end

    def output_mappings
      extension_elements&.io_mapping&.outputs || []
    end

    # Tasks and events with output mappings export only the mapped results.
    def propagate_unmapped_variables?
      output_mappings.blank?
    end

    def input_mappings_expression
      return @input_mappings_expression if defined?(@input_mappings_expression)
      @input_mappings_expression = MappingExpression.new(self, :input, input_mappings) if input_mappings.any?
    end

    def output_mappings_expression
      return @output_mappings_expression if defined?(@output_mappings_expression)
      @output_mappings_expression = MappingExpression.new(self, :output, output_mappings) if output_mappings.any?
    end

    def input_collection_expression
      expression("zeebe:loopCharacteristics inputCollection", multi_instance&.input_collection)
    end

    def output_element_expression
      expression("zeebe:loopCharacteristics outputElement", multi_instance&.output_element)
    end

    def compile_expressions(mode = :both)
      super
      unless mode == :runtime
        MappingExpression.validate!(self, :input, input_mappings)
        MappingExpression.validate!(self, :output, output_mappings)
      end

      if mode == :validate
        Expression.validate!(multi_instance&.input_collection, element: self, attribute: "zeebe:loopCharacteristics inputCollection")
        Expression.validate!(multi_instance&.output_element, element: self, attribute: "zeebe:loopCharacteristics outputElement")
      else
        input_mappings_expression
        output_mappings_expression
        input_collection_expression
        output_element_expression&.variable_name
      end
    end
  end

  class Activity < Step
  end
end
