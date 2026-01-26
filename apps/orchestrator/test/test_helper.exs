# Exclude integration tests (require external services) and docker tests (require Dockerfile access)
# Docker tests can be run explicitly with: mix test --include docker
ExUnit.start(exclude: [:integration, :docker])
