# frozen_string_literal: true

require "test_helper"

module BPMN

  describe ExclusiveGateway do
    let(:sources) { fixture_source("exclusive_gateway_test.bpmn") }
    let(:context) { BPMN.new(sources) }

    describe :definition do
      let(:process) { context.process_by_id("ExclusiveGatewayTest") }
      let(:exclusive_gateway) { process.element_by_id("ExclusiveGateway") }
      let(:flow_ok) { process.element_by_id("FlowOK") }
      let(:flow_not_ok) { process.element_by_id("FlowNotOK") }
      let(:flow_default)  { process.element_by_id("FlowDefault") }

      it "should parse the gateway" do
        _(exclusive_gateway).wont_be_nil
        _(exclusive_gateway.default).wont_be_nil
        _(flow_ok).wont_be_nil
        _(flow_not_ok).wont_be_nil
        _(flow_default).wont_be_nil
      end
    end

    describe :execution do
      let(:execution) { @execution }
      let(:exclusive_gateway) { execution.child_by_step_id("ExclusiveGateway") }
      let(:end_ok) { execution.child_by_step_id("EndOK") }
      let(:end_not_ok) { execution.child_by_step_id("EndNotOK") }
      let(:end_default) { execution.child_by_step_id("EndDefault") }

      it "finishes each path at a terminal merge and leaves its scope after the last path" do
        xml = fixture_source("terminal_gateway.bpmn")
        root = BPMN.new(xml).start
        scope = root.child_by_step_id("Scope")
        _(scope.child_by_step_id("Done").completed?).must_equal true
        _(scope.child_by_step_id("Task").waiting?).must_equal true
        _(scope.ended?).must_equal false
        _(root.child_by_step_id("After")).must_be_nil

        root = BPMN.restore(xml, execution_state: root.serialize)
        scope = root.child_by_step_id("Scope")
        scope.child_by_step_id("Task").signal({record_id: "created"})
        _(scope.children_by_step_id("Done").count(&:completed?)).must_equal 2
        _(scope.completed?).must_equal true
        _(root.children_by_step_id("After").size).must_equal 1
        _(root.child_by_step_id("After").scope_variables["record_id"]).must_equal "created"
        root.child_by_step_id("After").signal
        _(root.completed?).must_equal true
      end

      it "waits at an unmatched decision and reevaluates it with the current variables" do
        gateway = context.element_by_id("ExclusiveGateway")
        gateway.outgoing.delete(gateway.default)
        gateway.default = nil
        root = context.start(variables: {action: "unknown"})
        decision = root.child_by_step_id("ExclusiveGateway")
        _(decision.waiting?).must_equal true
        _(decision.wait_reason).must_equal "no_matching_sequence_flow"
        _(decision.tokens_out).must_be_empty
        root.variables["action"] = "ok"
        decision.continue
        _(decision.wait_reason).must_be_nil
        _(root.child_by_step_id("EndOK").completed?).must_equal true
      end

      describe :happy_path do
        before { @execution = context.start(variables: { action: "ok" }) }

        it "should complete ok" do
          _(execution.ended?).must_equal true
          _(end_ok).wont_be_nil
          _(end_not_ok).must_be_nil
          _(end_default).must_be_nil
        end
      end

      describe :default_path do
        before { @execution = context.start(variables: { action: "¯\_(ツ)_/¯" }) }

        it "should complete ok" do
          _(execution.ended?).must_equal true
          _(end_ok).must_be_nil
          _(end_not_ok).must_be_nil
          _(end_default).wont_be_nil
        end
      end
    end
  end

  describe ParallelGateway do
    let(:sources) { fixture_source("parallel_gateway_test.bpmn") }
    let(:context) { BPMN.new(sources) }

    describe :definition do
      let(:process) { context.process_by_id("ParallelGatewayTest") }
      let(:split) { process.element_by_id("Split") }
      let(:join) { process.element_by_id("Join") }
      let(:task_a) { process.element_by_id("TaskA") }
      let(:task_b) { process.element_by_id("TaskB") }

      it "should parse the gateway" do
        _(split).wont_be_nil
        _(join).wont_be_nil
        _(task_a).wont_be_nil
        _(task_b).wont_be_nil
      end
    end

    describe :execution do
      before { @execution = context.start }

      let(:execution) { @execution }
      let(:split) { execution.child_by_step_id("Split") }
      let(:join) { execution.child_by_step_id("Join") }
      let(:task_a) { execution.child_by_step_id("TaskA") }
      let(:task_b) { execution.child_by_step_id("TaskB") }

      it "should diverge at the first gateway" do
        _(split.ended?).must_equal true
        _(join).must_be_nil
        _(execution.children.count).must_equal 4
      end

      describe :converging do
        before { task_a.signal }

        it "should wait when first token arrives" do
          _(task_a.ended?).must_equal true
          _(task_b.ended?).must_equal false
          _(join.ended?).must_equal false
        end

        describe :join do
          before { task_b.signal }

          it "should continue from join gateway" do
            _(execution.ended?).must_equal true
            _(task_a.ended?).must_equal true
            _(task_b.ended?).must_equal true
            _(join.ended?).must_equal true
          end
        end
      end
    end
  end

  describe EventBasedGateway do
    let(:sources) { fixture_source("event_based_gateway_test.bpmn") }
    let(:context) { BPMN.new(sources) }

    describe :definition do
      let(:process) { context.process_by_id("EventBasedGatewayTest") }
      let(:gateway) { process.element_by_id("EventBasedGateway") }
      let(:message_event) { process.element_by_id("MessageEvent") }
      let(:timer_event) { process.element_by_id("TimerEvent") }
      let(:end_message) { process.element_by_id("EndMessage") }
      let(:end_timer) { process.element_by_id("EndTimer") }

      it "should parse the gateway" do
        _(gateway).wont_be_nil
        _(message_event).wont_be_nil
        _(timer_event).wont_be_nil
        _(end_message).wont_be_nil
        _(end_timer).wont_be_nil
      end
    end

    describe :execution do
      before { @execution = context.start }

      let(:execution) { @execution }
      let(:gateway) { execution.child_by_step_id("EventBasedGateway") }
      let(:message_event) { execution.child_by_step_id("MessageEvent") }
      let(:timer_event) { execution.child_by_step_id("TimerEvent") }
      let(:end_message) { execution.child_by_step_id("EndMessage") }
      let(:end_timer) { execution.child_by_step_id("EndTimer") }

      it "should diverge at the event gateway" do
        _(gateway.ended?).must_equal true
        _(message_event.ended?).must_equal false
        _(timer_event.ended?).must_equal false
      end

      it "cancels only catches from the winning gateway activation after restore" do
        execution.execute_step(gateway.step)
        root = BPMN.restore(sources, execution_state: execution.serialize)
        messages = root.children_by_step_id("MessageEvent")
        timers = root.children_by_step_id("TimerEvent")

        messages.first.signal
        _(timers.first.terminated?).must_equal true
        _(timers.last.waiting?).must_equal true
        _(root.ended?).must_equal false
        timers.last.signal
        _(messages.last.terminated?).must_equal true
        _(root.completed?).must_equal true
      end

      it "recognizes competing catches in a snapshot saved before gateway activation ids" do
        state = JSON.parse(execution.serialize)
        state.fetch("children").each { |child| child.delete("event_gateway_id") }
        root = BPMN.restore(sources, execution_state: state)
        root.child_by_step_id("TimerEvent").signal

        _(root.child_by_step_id("MessageEvent").terminated?).must_equal true
        _(root.completed?).must_equal true
      end

      describe :event_occurs do
        before { message_event.signal }

        it "should complete the process" do
          _(execution.ended?).must_equal true
          _(message_event.ended?).must_equal true
          _(timer_event.terminated?).must_equal true
          _(end_message.ended?).must_equal true
          _(end_timer).must_be_nil
        end
      end
    end
  end

  describe InclusiveGateway do
    let(:sources) { fixture_source("inclusive_gateway_test.bpmn") }
    let(:context) { BPMN.new(sources) }

    describe :definition do
      let(:process) { context.process_by_id("InclusiveGatewayTest") }
      let(:split) { process.element_by_id("Split") }
      let(:join) { process.element_by_id("Join") }
      let(:receive_order) { process.element_by_id("ReceiveOrder") }
      let(:check_laptop_parts) { process.element_by_id("CheckLaptopParts") }
      let(:check_prices) { process.element_by_id("CheckPrices") }
      let(:check_printer_parts) { process.element_by_id("CheckPrinterParts") }

      it "should parse the gateway" do
        _(split).wont_be_nil
        _(join).wont_be_nil
      end
    end

    describe :execution do
      before { @execution = context.start }

      let(:execution) { @execution }
      let(:split) { execution.child_by_step_id("Split") }
      let(:join) { execution.child_by_step_id("Join") }
      let(:receive_order) { execution.child_by_step_id("ReceiveOrder") }
      let(:check_laptop_parts) { execution.child_by_step_id("CheckLaptopParts") }
      let(:check_prices) { execution.child_by_step_id("CheckPrices") }
      let(:check_printer_parts) { execution.child_by_step_id("CheckPrinterParts") }

      it "should wait at receive order task" do
        _(receive_order.ended?).must_equal false
      end

      describe :first_path do
        before { receive_order.signal({ include_laptop_parts: true, include_printer_parts: false }) }

        it "should create correct task" do
          _(check_laptop_parts).wont_be_nil
          _(check_laptop_parts.ended?).must_equal false
          _(check_printer_parts).must_be_nil
          _(check_prices).must_be_nil
        end
      end

      describe :second_path do
        before { receive_order.signal({ include_laptop_parts: false, include_printer_parts: true }) }

        it "should create correct task" do
          _(check_laptop_parts).must_be_nil
          _(check_printer_parts).wont_be_nil
          _(check_prices).must_be_nil
        end
      end

      describe :default_path do
        before { receive_order.signal({ include_laptop_parts: false, include_printer_parts: false }) }

        it "should create the default task" do
          _(check_laptop_parts).must_be_nil
          _(check_printer_parts).must_be_nil
          _(check_prices).wont_be_nil
        end
      end

      describe :multiple_paths do
        before { receive_order.signal({ include_laptop_parts: true, include_printer_parts: true }) }

        it "should create the correct tasks" do
          _(check_laptop_parts).wont_be_nil
          _(check_printer_parts).wont_be_nil
          _(check_prices).must_be_nil
        end

        describe :resume_first do
          before { check_laptop_parts.signal }

          it "should wait at join gateway" do
            _(check_laptop_parts.ended?).must_equal true
            _(check_printer_parts.ended?).must_equal false
          end

          describe :resume_second do
            before { check_printer_parts.signal }

            it "should complete the process" do
              _(execution.ended?).must_equal true
              _(check_printer_parts.ended?).must_equal true
            end
          end
        end
      end
    end
  end
end
