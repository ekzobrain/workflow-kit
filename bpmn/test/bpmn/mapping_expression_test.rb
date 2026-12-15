# frozen_string_literal: true

require "test_helper"

module BPMN
  describe MappingExpression do
    def xml(direction: "input", fields: nil)
      fields ||= [["amount", "=total"], ["price", "=amount / qty"], ["data.price", "=amount / qty"]]
      mappings = fields.map do |target, source|
        %(<zeebe:#{direction} target=#{target.encode(xml: :attr)} source=#{source.encode(xml: :attr)}/>)
      end.join
      <<~XML
        <bpmn:definitions xmlns:bpmn="http://www.omg.org/spec/BPMN/20100524/MODEL" xmlns:zeebe="http://camunda.org/schema/zeebe/1.0">
          <bpmn:process id="demo" isExecutable="true">
            <bpmn:startEvent id="Start"><bpmn:outgoing>a</bpmn:outgoing></bpmn:startEvent>
            <bpmn:sequenceFlow id="a" sourceRef="Start" targetRef="Task"/>
            <bpmn:serviceTask id="Task">
              <bpmn:extensionElements><zeebe:ioMapping>#{mappings}</zeebe:ioMapping></bpmn:extensionElements>
              <bpmn:incoming>a</bpmn:incoming><bpmn:outgoing>b</bpmn:outgoing>
            </bpmn:serviceTask>
            <bpmn:sequenceFlow id="b" sourceRef="Task" targetRef="End"/>
            <bpmn:endEvent id="End"><bpmn:incoming>b</bpmn:incoming></bpmn:endEvent>
          </bpmn:process>
        </bpmn:definitions>
      XML
    end

    def runtime(source = xml)
      Definitions.from_xml(source, mode: :runtime).processes
    end

    it "validates original expressions without retaining trees, then compiles only the combined context" do
      FEEL.clear_expression_cache
      Definitions.from_xml(xml, mode: :validate)
      _(FEEL.tree_cache.size).must_equal 0
      _(FEEL.expression_cache.size).must_equal 0
      graph = runtime
      _(FEEL.tree_cache.size).must_equal 1
      _(FEEL.expression_cache.size).must_equal 1
      _(graph).must_be :frozen?
      task = graph.first.element_by_id("Task")
      assert_raises(FrozenError) { task.input_mappings.first.source.replace("=0") }
      assert_raises(FrozenError) { task.outgoing.clear }
      _(task.input_mappings_expression.evaluate(total: 30, qty: 3)["data"]["price"]).must_equal 10
    end

    it "reports the failing source at publication including its target" do
      error = assert_raises(SyntaxError) do
        Definitions.from_xml(xml(direction: "output", fields: [["data.cost", "=x +"]]), mode: :validate)
      end
      _(error.element_id).must_equal "Task"
      _(error.attribute).must_equal 'zeebe:output source (target "data.cost")'
      _(error.expression).must_equal "=x +"
    end

    it "rejects a scalar and a nested target in either order at publication" do
      [["a", "a.b"], ["a.b", "a"], ["a..b"], [""]].each do |targets|
        error = assert_raises(InvalidDefinitionError) do
          Definitions.from_xml(xml(fields: targets.map { |key| [key, "=1"] }), mode: :validate)
        end
        _(error.message).must_include "Task"
        _(error.message).must_include "zeebe:input"
      end
    end

    it "validates every source of a repeated target and keeps its last assignment at runtime" do
      fields = [["data.cost", "=unreachable"], ["data.cost", "=amount / qty"]]
      source = xml(direction: "output", fields: fields)
      Definitions.from_xml(source, mode: :validate)
      expression = runtime(source).first.element_by_id("Task").output_mappings_expression
      warnings = []
      expression.evaluate({ amount: 3, qty: 0 }, warnings: warnings)
      _(warnings.map(&:source)).must_equal ["=amount / qty"]
      assert_raises(SyntaxError) { Definitions.from_xml(source.sub("=unreachable", "=1 +"), mode: :validate) }
    end

    it "identifies repeated expressions by position and keeps null semantics" do
      expression = runtime.first.element_by_id("Task").input_mappings_expression
      warnings = []
      result = expression.evaluate({ total: 10, qty: 0 }, warnings: warnings)
      _(result).must_equal({ "amount" => 10, "price" => nil, "data" => { "price" => nil } })
      _(warnings.map(&:target)).must_equal ["price", "data.price"]
      _(warnings.map(&:position).uniq.size).must_equal 2
      warnings.each do |warning|
        _(warning.element_id).must_equal "Task"
        _(warning.mapping).must_equal :input
        _(warning.source).must_equal "=amount / qty"
        _(warning.reason).must_equal :division_by_zero
        _(expression.text.delete_prefix("=")[warning.position]).must_equal "amount / qty"
      end
    end

    it "locates a subexpression after Unicode, escaped strings and a trailing line comment" do
      fields = [["data.name", 'café "A"'], ["number", "=1 // count"], ["data.cost", "=1 + (total / qty)"]]
      expression = runtime(xml(fields: fields)).first.element_by_id("Task").input_mappings_expression
      error = assert_raises(MappingError) { expression.evaluate({ total: 10, qty: 0 }, strict: true) }
      _(error).must_be_kind_of FEEL::EvaluationError
      _(error.reason).must_equal :division_by_zero
      _(error.target).must_equal "data.cost"
      _(error.source).must_equal "=1 + (total / qty)"
      _(error.mapping).must_equal :input
      _(error.element_id).must_equal "Task"
    end

    it "reports output warnings during execution without evaluating a custom function twice" do
      previous = BPMN.config.mapping_warning
      functions = FEEL.config.functions
      calls = 0
      FEEL.config.functions = functions.merge("probe" => -> { calls += 1; 0 })
      warnings = []
      BPMN.config.mapping_warning = warnings.method(:push)
      graph = runtime(xml(direction: "output", fields: [["item.price", "=10 / probe()"]]))
      root = Context.new(processes: graph).start
      root.child_by_step_id("Task").signal({})
      _(root.variables.fetch("item").fetch("price")).must_be_nil
      _(calls).must_equal 1
      _(warnings.map(&:target)).must_equal ["item.price"]
      _(warnings.first.mapping).must_equal :output
    ensure
      BPMN.config.mapping_warning = previous
      FEEL.config.functions = functions
    end
  end
end
