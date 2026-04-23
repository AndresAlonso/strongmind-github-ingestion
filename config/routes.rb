Rails.application.routes.draw do
  root "home#show"
  get "health", to: "health#show"
  get "push_events", to: "push_events#index"
  get "push_events/:id", to: "push_events#show"
  get "pipeline_jobs", to: "pipeline_jobs#index"
end
