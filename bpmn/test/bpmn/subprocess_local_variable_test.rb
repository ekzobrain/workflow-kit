# frozen_string_literal: true

require "test_helper"

module BPMN

  # A sub-process can declare a variable local via an input mapping. Writing to it
  # inside the sub-process updates the local copy (visible there), but it does not
  # leak into the parent on completion — unless an output mapping exposes it.
  describe "Sub-process local variable" do
    let(:source) { fixture_source("subprocess_local_variable.bpmn") }
    let(:context) { BPMN.new(source) }

    # The gem leaves script tasks waiting; run them (recursively) to drive inline.
    def drive(execution)
      100.times do
        node = next_automated(execution)
        break unless node
        node.run
      end
    end

    def next_automated(execution)
      execution.children.each do |child|
        return child if child.waiting? && child.step.is_a?(BPMN::ServiceTask)
        nested = next_automated(child)
        return nested if nested
      end
      nil
    end

    it "keeps a written local variable local, while an output mapping exports its updated value" do
      execution = context.start(variables: { x: 10 })
      drive(execution)

      _(execution.completed?).must_equal true
      _(execution.variables["x"]).must_equal 10      # local write did NOT leak to the parent
      _(execution.variables["x_out"]).must_equal 11  # output mapping exported the updated local (proves the write was visible inside)
    end

    it "updates an inherited variable as soon as the task ends, even when the subprocess exports a different name" do
      inherited = source.sub('<zeebe:input source="=x" target="x" />', '')
      root = BPMN.new(inherited).start(variables: { x: 10 })
      task_results = []
      previous_listener = BPMN.config.listener
      BPMN.config.listener = lambda do |(event, data)|
        task_results << root.variables["x"] if event == :execution_ended && data[:execution].step.id == "Calc"
      end
      drive(root)

      _(task_results).must_equal [11]
      _(root.variables).must_equal({ "x" => 11, "x_out" => 11 })
    ensure
      BPMN.config.listener = previous_listener
    end

    it "forwards child results buffered in a subprocess by an older engine" do
      execution = context.start(variables: { x: 10, lines: [] })
      execution.child_by_step_id("Sub").variables.merge!("x" => 15, "lines" => [8, 3])
      restored = context.restore(execution.serialize)
      drive(restored)

      _(restored.variables).must_equal({ "x" => 10, "x_out" => 16, "lines" => [8, 3] })
    end
  end
end
