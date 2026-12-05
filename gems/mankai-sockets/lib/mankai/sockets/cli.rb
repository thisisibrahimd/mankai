# frozen_string_literal: true

require "fileutils"

module Mankai
  module Sockets
    # `hanami sockets ...` commands. Loaded only when the gem is in the Gemfile's :cli group.
    #
    # @api private
    # @since 0.1.0
    module CLI
      # Hanami 3.0 passes `out`; 3.1 passes `stdout`.
      #
      # @api private
      # @since 0.1.0
      module Output
        private

        # @api private
        # @since 0.1.0
        def output
          return out if respond_to?(:out, true)
          return stdout if respond_to?(:stdout, true)

          $stdout
        end
      end

      # Copies the browser client into the app and prints the provider, route and migration
      # steps. With hanami-assets bundled the client goes to app/assets/js, where the asset
      # build picks it up; without it, to public/js, which the app serves with Rack::Static.
      #
      # @api private
      # @since 0.1.0
      class Install < Hanami::CLI::Commands::App::Command
        include Output

        desc "Install the browser client and print the socket settings"

        option :backend, default: "sql", values: %w[sql memory],
          desc: "Backend to install (sql needs mankai-sockets-sql in the :cli group)"

        # @api private
        # @since 0.1.0
        def call(backend:, **)
          assets = Hanami.respond_to?(:bundled?) && Hanami.bundled?("hanami-assets")
          copy_client(assets ? %w[app assets js] : %w[public js])
          output.puts Snippets.provider(backend: backend)
          output.puts(assets ? Snippets::ASSETS : Snippets::STATIC)
          install_migration if backend == "sql"
        end

        private

        # @api private
        # @since 0.1.0
        def copy_client(parts)
          source = File.expand_path("../../../js/mankai-sockets.js", __dir__)
          target_dir = File.join(app.root.to_s, *parts)
          FileUtils.mkdir_p(target_dir)
          target = File.join(target_dir, "mankai-sockets.js")
          FileUtils.cp(source, target)
          output.puts "Created #{target}"
        end

        # @api private
        # @since 0.1.0
        def install_migration
          if defined?(Mankai::Sockets::SQL::Migration)
            Mankai::Sockets::SQL::Migration.install(root: app.root, out: output)
          else
            output.puts <<~TEXT
              mankai-sockets-sql is not loaded, so no migration was written. Add it to the Gemfile
              with group: [:default, :cli], run bundle install, and run this command again.
            TEXT
          end
        end
      end

      # The text the installer prints. Kept apart from the command so it reads as plain Ruby.
      #
      # @api private
      # @since 0.1.0
      module Snippets
        module_function

        # @api private
        # @since 0.1.0
        def provider(backend:)
          backend_line =
            if backend == "sql"
              %(config.backend = Mankai::Sockets::SQL.backend(gateway: "db.gateway"))
            else
              "config.backend = :memory"
            end
          sql_require = backend == "sql" ? %(\nrequire "mankai/sockets/sql") : ""

          <<~TEXT

            Add a provider, a channel and a route:

            # config/providers/sockets.rb
            require "mankai/sockets"#{sql_require}

            Hanami.app.register_provider(:sockets, namespace: true, from: :mankai_sockets, source: :sockets) do
              configure do |config|
                #{backend_line}
                config.authenticator = lambda do |request, _token_subject|
                  user_id = request.session[:user_id]
                  user_id && Mankai::Sockets::Identity.new(key: "user:\#{user_id}", value: user_id)
                end
                config.allowed_origins = :same_origin
                config.channels = {"chat" => "channels.chat"} # app/channels/chat.rb
              end
            end

            # config/routes.rb
            mount Hanami.app["sockets.endpoint"], at: "/sockets"

            # config/app.rb: the authenticator reads the session, so enable sessions
            # (rack-session needs a secret of at least 64 bytes)
            config.actions.sessions = :cookie, {secret: settings.session_secret}
          TEXT
        end

        # @api private
        # @since 0.1.0
        ASSETS = <<~TEXT

          Import the client from your entry point, e.g. app/assets/js/app.js:

          import {createConsumer} from "./mankai-sockets.js";

        TEXT

        # @api private
        # @since 0.1.0
        STATIC = <<~TEXT

          Serve public/js and load the client from a module script file:

          # config/app.rb
          require "rack/static"
          config.middleware.use Rack::Static, urls: ["/js"], root: File.expand_path("../public", __dir__)

          // public/js/app.js
          import {createConsumer} from "./mankai-sockets.js";

        TEXT
      end
    end
  end
end

Hanami::CLI.register "sockets" do |prefix|
  prefix.register "install", Mankai::Sockets::CLI::Install
end
