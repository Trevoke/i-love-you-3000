defmodule OrchestratorWebWeb.DashboardLiveTest do
  use OrchestratorWebWeb.ConnCase, async: true
  import Phoenix.LiveViewTest

  describe "mount" do
    test "renders dashboard with project name", %{conn: conn} do
      {:ok, view, html} = live(conn, "/projects/test-project")
      assert html =~ "test-project"
      assert html =~ "DAG Progress"
      assert html =~ "Activity"
    end
  end
end
