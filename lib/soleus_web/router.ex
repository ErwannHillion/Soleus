defmodule SoleusWeb.Router do
  use SoleusWeb, :router

  pipeline :browser do
    plug :accepts, ["html"]
    plug :fetch_session
    plug :fetch_live_flash
    plug :put_root_layout, html: {SoleusWeb.Layouts, :root}
    plug :protect_from_forgery
    plug :put_secure_browser_headers
  end

  pipeline :api do
    plug :accepts, ["json"]
  end

  scope "/", SoleusWeb do
    pipe_through :browser

    live "/", DashboardLive, :home
    live "/forme", DashboardLive, :form
    live "/seances", DashboardLive, :sessions
    live "/courbe", DashboardLive, :curve
    live "/corps", DashboardLive, :body
    live "/foulee", DashboardLive, :gait
    live "/carte", DashboardLive, :map
    live "/segments", SegmentsLive, :index
    live "/series", SeriesLive, :index
    live "/compare", DashboardLive, :compare
    live "/plan", PlanLive, :index
    get "/plan.ics", PlanCalendarController, :show
    live "/bilan", ReportLive, :index
    live "/seance/:id", ActivityLive, :show
    live "/predictions", DashboardLive, :predictions
  end

  # Other scopes may use custom stacks.
  # scope "/api", SoleusWeb do
  #   pipe_through :api
  # end

  # Enable LiveDashboard and Swoosh mailbox preview in development
  if Application.compile_env(:soleus, :dev_routes) do
    # If you want to use the LiveDashboard in production, you should put
    # it behind authentication and allow only admins to access it.
    # If your application does not have an admins-only section yet,
    # you can use Plug.BasicAuth to set up some basic authentication
    # as long as you are also using SSL (which you should anyway).
    import Phoenix.LiveDashboard.Router

    scope "/dev" do
      pipe_through :browser

      live_dashboard "/dashboard", metrics: SoleusWeb.Telemetry
      forward "/mailbox", Plug.Swoosh.MailboxPreview
    end
  end
end
