# frozen_string_literal: true

require_relative "app/boot"
require_relative "app/dashboard"
require "sidekiq/web"

map "/sidekiq" do
  run Sidekiq::Web
end

map "/" do
  run MigrationLab::Dashboard.new
end
