Rails.application.routes.draw do
  # Drawn on the device, in an app with compiled Rails.
  local_first do
    root "products#index"
    resources :products, only: [:create, :show]
  end

  # Drawn by the server.
  resources :orders do
    get :done, on: :collection
  end
  get "reviews", to: "reviews#index"
  get "gallery", to: "reviews#index"
  get "catalog", to: "reviews#index"
  get "place", to: "reviews#index"

  # What the server holds, for the runner.
  get "probe/products", to: "probe#products"
  get "probe/orders", to: "probe#orders"
  get "up", to: "probe#up"
end
