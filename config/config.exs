# This file is responsible for configuring your umbrella
# and **all applications** and their dependencies with the
# help of the Config module.
#
# Note that all applications in your umbrella share the
# same configuration and dependencies, which is why they
# all use the same configuration file. If you want different
# configurations or dependencies per app, it is best to
# move said applications out of the umbrella.
# This file is responsible for configuring your application
# and its dependencies with the aid of the Config module.
#
# This configuration file is loaded before any dependency and
# is restricted to this project.

# General application configuration
import Config

# Configure the orchestrator app to use the shared PubSub
config :orchestrator,
  pubsub: OrchestratorWeb.PubSub

config :orchestrator_web,
  generators: [timestamp_type: :utc_datetime],
  projects_base_path: System.get_env("ORCHESTRATOR_PROJECTS_PATH", "~/src/projects")

# Configure the endpoint
config :orchestrator_web, OrchestratorWebWeb.Endpoint,
  url: [host: "localhost"],
  adapter: Bandit.PhoenixAdapter,
  render_errors: [
    formats: [json: OrchestratorWebWeb.ErrorJSON],
    layout: false
  ],
  pubsub_server: OrchestratorWeb.PubSub,
  live_view: [signing_salt: "+y/JV1xa"]

# Configure Elixir's Logger
config :logger, :default_formatter,
  format: "$time $metadata[$level] $message\n",
  metadata: [:request_id]

# Use Jason for JSON parsing in Phoenix
config :phoenix, :json_library, Jason

# Import environment specific config. This must remain at the bottom
# of this file so it overrides the configuration defined above.
import_config "#{config_env()}.exs"

# Sample configuration:
#
#     config :logger, :console,
#       level: :info,
#       format: "$date $time [$level] $metadata$message\n",
#       metadata: [:user_id]
#
