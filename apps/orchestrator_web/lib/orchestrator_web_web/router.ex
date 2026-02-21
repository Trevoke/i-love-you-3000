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

    # Tabbed project views
    live "/projects/:project_name/pipeline", PipelineLive, :index
    live "/projects/:project_name/agents", AgentsLive, :index
    live "/projects/:project_name/skills", SkillsLive, :index
    live "/projects/:project_name/runs", RunsLive, :index
    live "/projects/:project_name/settings", Settings.ProjectSettingsLive, :index

    # Legacy route — redirects to runs tab
    live "/projects/:project_name", PipelineListLive, :index

    # Pipeline detail (unchanged)
    live "/projects/:project_name/runs/:run_id", PipelineDetailLive, :index

    # Old settings/agents route — keep temporarily for backwards compatibility
    live "/projects/:project_name/settings/agents", Settings.AgentsLive, :index
  end

  scope "/api", OrchestratorWebWeb do
    pipe_through :api
  end
end
