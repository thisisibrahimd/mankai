# frozen_string_literal: true

# Loaded by Hanami webconsole (3.1+) in development, through this gem's `hanami_diagnostics`
# gemspec metadata. It may load before the gem itself, so it registers by class name, and only
# autoloads the (dependency-free) diagnostic class for when an error needs it.
module Mankai
  module Workflows
    module SQL
      autoload :Diagnostics, File.expand_path("diagnostics", __dir__)
    end
  end
end

Hanami::Diagnostics.register "Sequel::DatabaseError", "Mankai::Workflows::SQL::Diagnostics::MissingTables"
