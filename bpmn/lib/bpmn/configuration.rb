# frozen_string_literal: true

module BPMN
  class Configuration
    attr_accessor :services, :listener, :message_publisher, :mapping_warning

    def initialize
      @services = HashWithIndifferentAccess.new
    end
  end
end
