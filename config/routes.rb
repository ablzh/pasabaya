Rails.application.routes.draw do
  draw :storage

  namespace :admin do
    root "no_show_incidents#index"
    resources :trip_reviews, only: [ :index, :show ]
    resources :no_show_incidents, only: [ :index, :show, :update ]
  end

  resources :chats, only: [ :index ]
  resources :ride_schedules, path: "regular-rides", only: [ :show, :edit, :update ] do
    member do
      patch :pause
      patch :resume
      patch :cancel_future
    end
  end
  resources :users, only: [ :show ]
  get "trips", to: "users#trips", as: :trips
  get "rides/from-:origin_slug-to-:destination_slug", to: "ride_posts#index", as: :route_rides
  resources :ride_posts, path: "rides" do
    member do
      patch :cancel
      patch :publish
      patch :close_requests
      patch :reopen_requests
    end
    resources :bookings, only: [ :create ]
    resources :chat_messages, only: %i[index create]
    resources :chat_reads, only: [ :create ]
    resources :reviews, only: [ :new, :create ], controller: "trip_reviews"
  end

  resources :bookings, only: [] do
    member do
      patch :accept
      patch :decline
      patch :cancel
    end
  end

  resources :route_subscriptions, only: [ :create, :destroy ]

  resources :notifications, only: [ :index, :show ] do
    collection do
      patch :mark_all_as_read
    end
  end

  resources :communities, only: [ :index, :show ] do
    resources :memberships, only: [ :create, :destroy ], controller: "community_memberships"
  end
  get "community_memberships/verify/:token", to: "community_memberships#verify", as: :verify_community_membership

  resource :session, only: [ :new, :create, :destroy ]
  resources :passwords, only: [ :new, :create ]
  get "passwords/reset", to: "passwords#edit", as: :reset_password
  post "passwords/reset", to: "passwords#update"
  get "passwords/:token/edit", to: "passwords#obsolete"
  match "passwords/:token", to: "passwords#obsolete", via: [ :put, :patch ]

  namespace :settings do
    resource :profile, only: [ :show, :update ]
    resource :email, only: [ :update ]
    resource :password, only: [ :update ]
    resource :user, only: [ :destroy ]
  end

  namespace :email do
    resource :confirmation, only: [ :show, :create ]
    get "confirmations/:token", to: "confirmations#obsolete"
  end

  get "sitemap.xml", to: "sitemaps#show", as: :sitemap, defaults: { format: :xml }
  get "privacy", to: "pages#privacy"
  get "terms", to: "pages#terms"

  get "sign_up", to: "registrations#new"
  post "sign_up", to: "registrations#create"
  get "sign_up/complete", to: "registrations#edit", as: :complete_registration
  post "sign_up/complete/open", to: "registrations#edit", as: :open_registration
  post "sign_up/complete", to: "registrations#complete"

  get "up" => "rails/health#show", as: :rails_health_check

  root "pages#home"
  resources :subscribers, only: [], param: :token do
    member do
      get :unsubscribe
    end
  end
end
