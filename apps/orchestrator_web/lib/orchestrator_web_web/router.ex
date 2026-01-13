defmodule OrchestratorWebWeb.Router do
  use OrchestratorWebWeb, :router

  pipeline :api do
    plug :accepts, ["json"]
  end

  scope "/api", OrchestratorWebWeb do
    pipe_through :api
  end
end
