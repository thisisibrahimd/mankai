#!/usr/bin/env ruby
# frozen_string_literal: true

# Turns `scripts/db-matrix list` into the JSON matrix used by the database
# workflow. Keep versions in tasks/Makefile.db as the single source of truth.

require "json"
require "uri"

HEALTH = {
  "postgres" => "pg_isready -U postgres",
  "mysql" => "mysqladmin ping -h 127.0.0.1 -uroot",
  "mariadb" => "mariadb-admin ping -h 127.0.0.1 -uroot"
}.freeze

rows = IO.popen(["scripts/db-matrix", "list"], &:read).lines.filter_map do |line|
  name, url = line.split
  next unless name && url

  [name, url]
end

entries = rows.map do |name, url|
  engine, version = name.split("-", 2)
  uri = URI.parse(url)
  {
    name: name,
    image: "#{engine}:#{version}",
    port: uri.port.to_s,
    internal_port: engine == "postgres" ? "5432" : "3306",
    url: url,
    health_cmd: HEALTH.fetch(engine)
  }
end

puts JSON.generate(include: entries)
