# frozen_string_literal: true

ROM::SQL.migration do
  change do
    create_table :greetings do
      primary_key :id
      String :message, null: false
    end
  end
end
