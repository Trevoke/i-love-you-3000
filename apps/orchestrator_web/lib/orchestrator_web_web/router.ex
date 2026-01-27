defmodule OrchestratorWebWeb.Router do
  use OrchestratorWebWeb, :router

  pipeline :browser do
    plug :accepts, ["html"]
    plug :fetch_session
    plug :fetch_live_flash
    plug :put_root_layout, html: {OrchestratorWebWeb.Layouts, :root}
    plug :protect_from_forgery
    plug :put_secure_browser_headers
  end

  pipeline :api do
    plug :accepts, ["json"]
  end

  scope "/", OrchestratorWebWeb do
    pipe_through :browser

    live "/", ProjectPickerLive, :index
    live "/projects/:project_name", PipelineListLive, :index
    live "/projects/:project_name/runs/:run_id", PipelineDetailLive, :index
    live "/projects/:project_name/settings", Settings.ProjectSettingsLive, :index
    live "/projects/:project_name/settings/agents", Settings.AgentsLive, :index
  end

  scope "/api", OrchestratorWebWeb do
    pipe_through :api
  end
end
