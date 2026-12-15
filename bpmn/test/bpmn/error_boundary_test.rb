# frozen_string_literal: true

require "test_helper"

module BPMN
  describe "Boundary error routing" do
    let(:source) { fixture_source("error_event_definition_test.bpmn") }
    let(:nested) { fixture_source("subprocess_boundary_error.bpmn") }

    def restore(source)
      processes = Definitions.from_xml(source, mode: :runtime).processes
      root = Context.new(processes: processes).start
      Context.new(processes: processes).restore(root.serialize)
    end

    it "does not match the display name or a differently cased code" do
      root = restore(source)
      task = root.child_by_step_id("ServiceTask")
      _(task.throw_error("Error_Unavailable")).must_be_nil
      _(task.throw_error("Unavailable")).must_be_nil
      _(task).must_be :waiting?
      _(root.child_by_step_id("Error")).must_be :waiting?
    end

    it "accepts a missing reference, an empty definition and a referenced error without a code" do
      [source.sub(' errorRef="Error_17xtctx"', ''),
       source.sub(/<bpmn:errorEventDefinition [^>]+>/, "<bpmn:errorEventDefinition/>"),
       source.sub(' errorCode="unavailable"', '')].each do |xml|
        root = restore(xml)
        task = root.child_by_step_id("ServiceTask")
        _(task.throw_error("different")).must_be_same_as root.child_by_step_id("Error")
        _(root.child_by_step_id("Error")).must_be :completed?
        _(root.child_by_step_id("EndFailed")).must_be :completed?
        _(task).must_be :terminated?
      end
    end

    it "prefers the specific code over an earlier catch-all and completes the selected event once" do
      fallback = <<~XML
        <bpmn:boundaryEvent id="Fallback" attachedToRef="ServiceTask">
          <bpmn:errorEventDefinition/>
        </bpmn:boundaryEvent>
      XML
      root = restore(source.sub('<bpmn:boundaryEvent', fallback + '<bpmn:boundaryEvent'))
      ended = []
      root.context.define_singleton_method(:notify_listener) do |type, execution:, **|
        ended << execution.step.id if type == :execution_ended
      end
      task = root.child_by_step_id("ServiceTask")
      selected = task.throw_error("unavailable", variables: { "errorCode" => "unavailable" })
      _(selected).must_be_same_as root.child_by_step_id("Error")
      _(selected).must_be :completed?
      _(ended.count("Error")).must_equal 1
      _(root.child_by_step_id("Fallback")).must_be :terminated?
      _(root.variables["errorCode"]).must_equal "unavailable"
    end

    it "does not interrupt a parallel sibling, even if it has a catch-all" do
      xml = source.sub('attachedToRef="ServiceTask"', 'attachedToRef="Other"')
        .sub('<bpmn:boundaryEvent', '<bpmn:serviceTask id="Other"/><bpmn:boundaryEvent')
        .sub(' errorRef="Error_17xtctx"', '')
      root = restore(xml)
      root.execute_step(root.step.element_by_id("Other"))
      task = root.child_by_step_id("ServiceTask")
      _(task.throw_error("unavailable")).must_be_nil
      _(root.child_by_step_id("Other")).must_be :waiting?
      _(root.child_by_step_id("Error")).must_be :waiting?
      _(root.child_by_step_id("EndFailed")).must_be_nil
    end

    it "checks the local catch-all before an outer specific code" do
      xml = nested.sub(/<bpmn:endEvent id="ErrorEnd">.*?<\/bpmn:endEvent>/m, <<~XML)
        <bpmn:serviceTask id="ErrorEnd"><bpmn:incoming>g1</bpmn:incoming></bpmn:serviceTask>
        <bpmn:boundaryEvent id="Local" attachedToRef="ErrorEnd">
          <bpmn:errorEventDefinition/>
        </bpmn:boundaryEvent>
      XML
      root = restore(xml)
      sub = root.child_by_step_id("Sub")
      _(sub.child_by_step_id("ErrorEnd").throw_error("boom").step.id).must_equal "Local"
      _(sub.child_by_step_id("Local")).must_be :completed?
      _(root.child_by_step_id("OnError")).must_be :terminated?
      _(root.child_by_step_id("Normal")).must_be :completed?
    end

    it "routes error end events by code across different declarations" do
      xml = nested.sub("<bpmn:process", '<bpmn:error id="Thrown" name="Different" errorCode="boom"/><bpmn:process')
        .sub('errorRef="Err"', 'errorRef="Thrown"')
      root = BPMN.new(xml).start
      _(root.child_by_step_id("OnError")).must_be :completed?
      _(root.child_by_step_id("Caught")).must_be :completed?
      _(root.child_by_step_id("Normal")).must_be_nil
    end

    it "rejects a broken reference instead of turning it into a catch-all" do
      xml = source.sub('errorRef="Error_17xtctx"', 'errorRef="Missing"')
      error = assert_raises(InvalidDefinitionError) { Definitions.from_xml(xml, mode: :validate) }
      _(error.message).must_include "Missing"
    end

    it "requires a code on an error thrown inside an executable subprocess" do
      [nested.sub(' errorCode="boom"', ''), nested.sub(' errorRef="Err"', '')].each do |xml|
        error = assert_raises(InvalidDefinitionError) { Definitions.from_xml(xml, mode: :validate) }
        _(error.message).must_include "ErrorEnd"
        _(error.message).must_include "errorCode"
      end
    end
  end
end
