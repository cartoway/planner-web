Rails.application.routes.draw do
  Healthcheck.routes(self)
  mount ActionCable.server => '/cable'

  get '/api/0.1/swagger_doc.json/:all(*format)' => redirect('/api/0.1/swagger_doc/%{all}%{format}') # Workaround for silly swagger-codegen
  get '/api/100/swagger_doc.json/:all(*format)' => redirect('/api/100/swagger_doc/%{all}%{format}') # Workaround for silly swagger-codegen
  mount ApiRoot => '/api'
  # Available in development, or when SMTP_DELIVERY_METHOD=letter_opener(_web) under production-like Docker.
  mount LetterOpenerWeb::Engine, at: '/letter_opener' if defined?(LetterOpenerWeb::Engine)

  # Design system / UI previews (Lookbook). Guard avoids boot errors if the gem is omitted from a custom bundle.
  if defined?(Lookbook::Engine)
    post '/lookbook/visual_regression/accept', to: 'lookbook/visual_regression#accept', as: :lookbook_visual_regression_accept
    post '/lookbook/visual_regression/accept_all', to: 'lookbook/visual_regression#accept_all', as: :lookbook_visual_regression_accept_all
    mount Lookbook::Engine, at: '/lookbook'
  end

  authenticated :user, -> user { user.admin? }  do
    match '/delayed_job' => DelayedJobWeb, :anchor => false, :via => [:get, :post]
    mount DelayedJobWeb, at: "/delayed_job"
    mount RailsPerformance::Engine, at: 'rails/performance'
    get 'admin/tools/performance', to: 'admin/tools#performance', as: :admin_tools_performance
    get 'admin/tools/delayed_job', to: 'admin/tools#delayed_job', as: :admin_tools_delayed_job
  end

  devise_for :users, :controllers => {
    :registrations => "registrations",
    :omniauth_callbacks => "omniauth_callbacks"
  }
  devise_for :vehicles
  devise_scope :user do
    unauthenticated do
      root 'index#index', as: :apikey_root, constraints: {url: /\?api_key=/}
      root 'devise/sessions#new', as: :unauthenticated_root
    end
  end

  get 'user_settings/:id' => 'users#show', :as => 'show_user'
  get 'edit_user_settings/:id' => 'users#edit_settings', :as => 'edit_user_settings'
  patch 'user_settings/:id' => 'users#update_settings', :as => 'update_user_settings'

  resource :workspace, only: [], controller: 'workspaces' do
    get :choose
    post :switch
    post :handoff
    # GET shows auto-POST form (prefetch must not burn the one-shot JTI).
    get :claim, action: :claim_prompt
    post :claim
  end

  resources :users, only: [:edit, :update] do
    member do
      get :password
      patch :set_password
    end
  end

  resources :identities, only: [:destroy]

  namespace :admin do
    resources :accounts do
      member do
        post :send_email
        post :anonymize
        post :revoke_device
        post :reauthorize_device
        patch :detach_membership
      end
    end
    delete 'accounts' => 'accounts#destroy_multiple'
    resources :users do
      member do
        get :send_email
      end
    end
    delete 'users' => 'users#destroy_multiple'
    resources :profiles
    resources :roles, except: [:show] do
      member do
        post :duplicate
      end
    end
    delete 'roles' => 'roles#destroy_multiple'
    resources :resellers
  end

  namespace :api_web, path: 'api-web' do
    namespace :v01, path: '0.1' do
      match 'destinations' => 'destinations#index', :as => 'destinations', via: [:get, :post]
      get 'destinations/:id/edit_position' => 'destinations#edit_position', :as => 'edit_position_destination'
      patch 'destinations/:id/update_position' => 'destinations#update_position', :as => 'update_position_destination'

      match 'stores' => 'stores#index', :as => 'stores', via: [:get, :post]
      get 'stores/:id/edit_position' => 'stores#edit_position', :as => 'edit_position_store'
      patch 'stores/:id/update_position' => 'stores#update_position', :as => 'update_position_store'
      get 'stores/:id' => 'stores#show'
      get 'stores/by_distance' => 'stores#by_distance', :as => 'stores_by_distance'

      get 'zonings/:id/edit' => 'zonings#edit', :as => 'edit_zoning'
      patch 'zonings/:id/edit' => 'zonings#update'
      match 'zonings/:zoning_id/zones' => 'zones#index', :as => 'zones', via: [:get, :post]

      get 'plannings/:id/edit' => 'plannings#edit', :as => 'edit_planning'
      get 'plannings/:planning_id/routes' => 'routes#index', :as => 'routes'
      get 'plannings/:id/print' => 'plannings#print', :as => 'print_planning'
      get 'plannings/:planning_id/routes/:id/print' => 'routes#print', :as => 'print_route'

      get 'stops/:id' => 'stops#show'
      get 'routes/:route_id/stops/by_index/:index' => 'stops#show'

      get 'visits/:id' => 'visits#show'

      get 'destinations/:id' => 'destinations#show'
    end
  end

  # get 'zonings/:zoning_id/edit' => 'zonings_api_web#edit', :as => 'edit_zoning'
  # patch 'zonings/:zoning_id/edit' => 'zonings_api_web#update'

  resources :tags
  delete 'tags' => 'tags#destroy_multiple'

  resources :customers do
    collection do
      get :import
      post :upload_dump
      delete :destroy_multiple
    end
    member do
      delete :delete_vehicle
      delete :delete_multiple_vehicles
      patch :duplicate
      patch :refresh_counters
      get :export
      post :external_callback
    end
  end

  resources :vehicle_usage_sets do
    collection do
      get :import, to: 'vehicle_usage_sets#import'
      get :import_template, to: 'vehicle_usage_sets#import_template'
      post :upload_csv, to: 'vehicle_usage_sets#upload_csv', :as => 'import_csv'
    end
    member do
      patch :reorder_vehicle_usages
    end
    patch 'duplicate'
  end
  delete 'vehicle_usage_sets' => 'vehicle_usage_sets#destroy_multiple'

  resources :vehicle_usages do
    member do
      patch :toggle
    end
  end

  # Before resources :destinations so /destinations/visits is not captured as :id.
  delete 'destinations/visits' => 'destinations#clear_visits', as: :destinations_visits
  resources :destinations do
    collection do
      get :map
      get :import_status
      patch :list_columns
    end
    member do
      post :append_visit
    end
  end
  get 'destination/import_template' => 'destinations#import_template'
  get 'destination/import' => 'destinations#import'
  post 'destinations/upload_csv' => 'destinations#upload_csv', :as => 'destinations_import_csv'
  post 'destinations/upload_tomtom' => 'destinations#upload_tomtom', :as => 'destinations_import_tomtom'
  delete 'destinations' => 'destinations#clear'

  resources :stores
  get 'store/import_template' => 'stores#import_template'
  get 'store/import' => 'stores#import'
  post 'stores/upload_csv' => 'stores#upload_csv', :as => 'stores_import_csv'
  delete 'stores' => 'stores#destroy_multiple'

  # Spreadsheet export: columns/skips in the request body (Puma caps QUERY_STRING at 10KB).
  # Prefer HTTP QUERY (RFC 10008) via: :query once Rails supports that verb natively.
  post 'plannings/export(.:format)' => 'plannings#index', as: :export_plannings, constraints: { format: /excel|csv/ }
  post 'plannings/:id/export(.:format)' => 'plannings#show', as: :export_planning, constraints: { format: /excel|csv/ }

  resources :plannings do
    collection do
      get :compare
    end
    patch ':route_id/:stop_id/move' => 'plannings#move'
    patch ':route_id/:stop_id/driver_move' => 'plannings#driver_move'
    patch ':route_id/:stop_id/move/:index' => 'plannings#move'
    patch ':route_id/move/' => 'plannings#move'
    delete ':route_id/:stop_id/destroy' => 'stops#destroy'
    post ':route_id/:store_reload_id/create_store_reload' => 'stops#create_store_reload'
    post ':route_id/create_regulatory_rest' => 'stops#create_regulatory_rest'
    get 'data_header'
    get 'operation_sync_preview'
    get 'summary'
    patch 'filter_routes'
    get 'refresh'
    get 'refresh_routes' => 'plannings#refresh_routes'
    get 'sidebar'
    get 'move_stops_modal'
    get 'extract_inactive_stops_modal'
    patch 'switch'
    patch 'duplicate'
    patch ':route_id/active/:active' => 'plannings#active'
    patch ':route_id/reverse_order' => 'plannings#reverse_order'
    patch ':route_id/:stop_id' => 'plannings#update_stop'
    get 'optimize' => 'plannings#optimize'
    get ':route_id/refresh' => 'plannings#refresh_route'
    get ':route_id/optimize' => 'plannings#optimize_route'
    delete 'optimize' => 'plannings#cancel_optimize'
    member do
      patch :apply_zonings
      patch :automatic_insert
      post :publish_operation
      post :sync_operation
    end
    resources :planning_states, only: [:index] do
      member do
        patch :reapply
        patch :pin
      end
    end
  end
  delete 'plannings' => 'plannings#destroy_multiple'

  resources :custom_attributes do
    patch 'update_default_value_partial' => 'custom_attributes#update_default_value_partial'
    patch 'update_mobile_visible_partial' => 'custom_attributes#update_mobile_visible_partial'
  end
  post 'reset_default_value_partial' => 'custom_attributes#reset_default_value_partial'
  post 'reset_mobile_visible_partial' => 'custom_attributes#reset_mobile_visible_partial'
  delete 'custom_attributes' => 'custom_attributes#destroy_multiple'

  resources :deliverable_units
  delete 'deliverable_units' => 'deliverable_units#destroy_multiple'

  resources :products
  delete 'products' => 'products#destroy_multiple'

  # Same body-export note as plannings/export above (switch to via: :query when Rails allows).
  post 'routes/:id/export(.:format)' => 'routes#show', as: :export_route, constraints: { format: /excel|csv/ }

  resources :routes, only: [:show, :update]

  get 'routes/:route_id/stops/by_index/:index' => 'stops#show'

  resources :stops, only: [:show, :edit, :update, :destroy] do
    member do
      post :create_store_reload
    end
  end

  resources :operations, only: [:index, :show, :update, :destroy] do
    collection do
      get :stops, to: 'operation_stops#index', as: :stops
    end
    member do
      post :close
      post :cancel
      post :demo
      delete :demo, action: :stop_demo
      post :reset_demo
      post :transmit
      post :send_driver_sms
      post :transmit_destinations
      post :send_delivery_notes
      post :fetch_device_status
      get :map
      get :search_stops
      get :routes
      get :export
    end
    resources :operation_routes, only: [:show], path: 'routes' do
      member do
        get :mobile
        get :media
        get :mobile_url
        get :depot
        post :transmit
        patch :update_position
        patch :update_status
        patch :transfer_stop
      end
    end
  end
  resources :operation_stops, only: [:show, :edit, :update] do
    member do
      get :delivery_note
      post :send_delivery_note
      patch :desk
    end
    resources :photos, only: [:create, :destroy], controller: 'stop_photos'
    resource :signature, only: [:create], controller: 'stop_signatures'
  end
  get 'stop_photos/*signed_id', to: 'stop_photos#show', as: :signed_stop_photo, format: false
  get 'stop_signatures/*signed_id', to: 'stop_signatures#show', as: :signed_stop_signature, format: false

  get 's/:token', to: 'delivery_trackings#show', as: :delivery_tracking

  get 'routes_by_vehicles/:vehicle_id' => 'routes_by_vehicles#show'
  get 'plannings_by_destinations/:destination_id' => 'plannings_by_destinations#show'
  get 'deliverables_by_vehicles/:vehicle_id' => 'deliverables_by_vehicles#show'

  get 'visits/:id' => 'visits#show'

  get '/zonings/new/planning/:planning_id' => 'zonings#new', as: :new_zonings_planning
  resources :zonings do
    get 'edit/planning/:planning_id' => 'zonings#edit'
    get 'planning/:planning_id' => 'zonings#show'
    patch 'duplicate'
    patch 'automatic' => 'zonings#automatic'
    patch 'automatic/planning/:planning_id' => 'zonings#automatic'
    patch 'from_planning/planning/:planning_id' => 'zonings#from_planning'
    patch 'isochrone' => 'zonings#isochrone'
    patch 'isodistance' => 'zonings#isodistance'
  end
  delete 'zonings' => 'zonings#destroy_multiple'

  resources :zones

  resources :order_arrays
  delete 'order_arrays' => 'order_arrays#destroy_multiple'

  get '/unsupported_browser' => 'index#unsupported_browser'

  get '/images/marker-home' => 'images#marker_home'
  get '/images/marker-home-:color' => 'images#marker_home'
  get '/images/marker' => 'images#marker'
  get '/images/marker-:color' => 'images#marker'
  get '/images/point' => 'images#point'
  get '/images/point-:color' => 'images#point'
  get '/images/square' => 'images#square'
  get '/images/square-:color' => 'images#square'
  get '/images/diamon' => 'images#diamon'
  get '/images/diamon-:color' => 'images#diamon'
  get '/images/star' => 'images#star'
  get '/images/star-:color' => 'images#star'
  get '/images/user' => 'images#user'
  get '/images/user-:color' => 'images#user'
  get '/images/point_large' => 'images#point_large'
  get '/images/point_large-:color' => 'images#point_large'

  # The priority is based upon order of creation: first created -> highest priority.
  # See how all your routes lay out with "rake routes".

  # You can have the root of your site routed with "root"
  root 'index#index'

  # Errors
  %w(404 406 422 500 504).each do |code|
    get code, to: 'errors#show', code: code
  end
end
