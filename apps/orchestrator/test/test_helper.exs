# Exclude integration tests (require external services) and docker tests (require Dockerfile access)
# Docker tests can be run explicitly with: mix test --include docker
Code.require_file("support/test_helpers.ex", __DIR__)
ExUnit.start(exclude: [:integration, :docker])
