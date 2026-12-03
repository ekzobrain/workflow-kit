# frozen_string_literal: true

require "test_helper"

module BPMN
  describe ReceiveTask do
    let(:xml) do
      <<~XML
        <definitions xmlns="http://www.omg.org/spec/BPMN/20100524/MODEL" targetNamespace="test">
          <message id="Msg" name="answer"/>
          <process id="receive" isExecutable="true">
            <startEvent id="Start"><outgoing>f1</outgoing></startEvent>
            <sequenceFlow id="f1" sourceRef="Start" targetRef="Wait"/>
            <receiveTask id="Wait" messageRef="Msg"><incoming>f1</incoming><outgoing>f2</outgoing></receiveTask>
            <sequenceFlow id="f2" sourceRef="Wait" targetRef="End"/>
            <endEvent id="End"><incoming>f2</incoming></endEvent>
          </process>
        </definitions>
      XML
    end

    it "resolves the message reference and receives it after a snapshot round trip" do
      root = BPMN.new(xml).start
      task = root.child_by_step_id("Wait")
      _(task.waiting?).must_equal true
      _(task.step.message.name).must_equal "answer"
      restored = BPMN.restore(xml, execution_state: root.serialize)
      restored.throw_message("other")
      _(restored.child_by_step_id("Wait").waiting?).must_equal true
      restored.throw_message("answer", variables: { "result" => 42 })
      _(restored.ended?).must_equal true
      _(restored.variables["result"]).must_equal 42
    end

    it "identifies a receive task with an unresolved reference at parse time" do
      _(-> { BPMN.new(xml.sub('messageRef="Msg"', 'messageRef="Missing"')) }).must_raise InvalidDefinitionError
    end
  end
end
