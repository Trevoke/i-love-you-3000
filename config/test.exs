import Config

# We don't run a server during test. If one is required,
# you can enable the server option below.
config :orchestrator_web, OrchestratorWebWeb.Endpoint,
  http: [ip: {127, 0, 0, 1}, port: 4002],
  secret_key_base: "9AlxvlDPOvKczJVggaYk0lHbrp4Xm5uMASXXrdxuK1D1kuBZyqholj8oUc6W4vYF",
  server: false

# Print only warnings and errors during test
config :logger, level: :warning

# Initialize plugs at runtime for faster test compilation
config :phoenix, :plug_init_mode, :runtime

# Sort query params output of verified routes for robust url comparisons
config :phoenix,
  sort_verified_routes_query_params: true

# Use mock runner in tests and disable pubsub (orchestrator_web isn't started)
config :orchestrator,
  sandbox_runner: Orchestrator.Sandbox.MockRunner,
  pubsub: nil,
  blackboard_port: 0

# Skip seeding in tests to avoid filesystem issues
config :orchestrator_web, :skip_seeding, true
