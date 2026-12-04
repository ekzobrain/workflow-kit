# frozen_string_literal: true

require "test_helper"

module BPMN

  describe "Multi Instance" do
    let(:sources) { fixture_source("multi_instance.bpmn") }
    let(:context) { BPMN.new(sources) }
    let(:process) { context.process_by_id("MultiInstance") }
    let(:notify) { process.element_by_id("Notify") }
    let(:each) { process.element_by_id("Each") }
    let(:start_event) { process.element_by_id("Start") }

    it "parses a parallel multi-instance task" do
      _(notify.multi_instance?).must_equal true
      _(notify.multi_instance.sequential?).must_equal false
      _(notify.multi_instance.input_collection).must_equal "=recipients"
      _(notify.multi_instance.input_element).must_equal "recipient"
      _(notify.multi_instance.output_collection).must_be_nil
    end

    it "parses a sequential multi-instance sub-process with output" do
      _(each.multi_instance?).must_equal true
      _(each.multi_instance.sequential?).must_equal true
      _(each.multi_instance.input_collection).must_equal "=orders"
      _(each.multi_instance.input_element).must_equal "order"
      _(each.multi_instance.output_collection).must_equal "results"
      _(each.multi_instance.output_element).must_equal "=order.total"
    end

    it "leaves non-multi-instance steps unaffected" do
      _(start_event.multi_instance?).must_equal false
      _(start_event.multi_instance).must_be_nil
    end

    it "takes the outgoing flow once after parallel subprocess instances reach terminate ends" do
      xml = sources.sub('isSequential="true"', 'isSequential="false"')
                   .sub('<bpmn:endEvent id="InnerEnd">', '<bpmn:endEvent id="InnerEnd"><bpmn:terminateEventDefinition/>')
      context = BPMN.new(xml)
      _(context.element_by_id("InnerEnd").is_terminate?).must_equal true
      root = context.start(variables: {orders: [{total: 4}, {total: 7}]})

      _(root.completed?).must_equal true
      _(root.variables["results"]).must_equal [4, 7]
      _(root.children_by_step_id("End").size).must_equal 1
      _(root.child_by_step_id("Each").multi_instance_instances.count(&:completed?)).must_equal 2
    end
  end
end
