Rails.application.routes.draw do
  resources :training_edit_approvals, only: %i[index show update]
  scanner_not_found = ->(_env) { [404, { "Content-Type" => "text/plain" }, ["Not Found"]] }
  match "dns-query", to: scanner_not_found, via: :all
  match "query", to: scanner_not_found, via: :all
  match "resolve", to: scanner_not_found, via: :all
  match "sitemap.xml", to: scanner_not_found, via: :all
  post "/", to: scanner_not_found
  get "favicon.ico", to: ->(_env) { [204, {}, []] }

  # Uploaded training evidence is stored under public/uploads/module_records.
  # Keep an authenticated Rails fallback so links also work when the web server
  # is not configured to serve the uploads directory directly.
  get "uploads/module_records/:filename",
    to: "uploads#module_record",
    as: :module_record_upload,
    constraints: { filename: /[^\/]+/ },
    format: false

  get "up" => "rails/health#show", as: :rails_health_check

  namespace :api do
    namespace :v1 do
      post "login", to: "sessions#create"
      post "jeevika-jankar-login", to: "sessions#create_jeevika_jankar"
      post "login/otp/send", to: "otp_logins#send_otp"
      post "login/otp/verify", to: "otp_logins#verify_otp"
      post "forgot-password/send-otp", to: "password_resets#send_otp"
      post "forgot-password/reset", to: "password_resets#reset"
      get "me", to: "sessions#show"
      get "jeevika-jankar-agreement", to: "vrp_agreements#show"
      post "jeevika-jankar-agreement", to: "vrp_agreements#accept"
      get "vrp-agreements", to: "vrp_agreements#index"
      get "vrp-agreements/:id", to: "vrp_agreements#show_record"
      post "translate", to: "translations#create"
      get "translate/languages", to: "translations#languages"
      get "user-dashboard", to: "user_dashboard#show"
      get "cc-performance", to: "cc_performance#show"
      get "user-dashboard/boxes", to: "user_dashboard#boxes"
      get "user-dashboard/configuration", to: "user_dashboard#configuration"
      get "user-dashboard/filters", to: "user_dashboard#filters"
      get "user-dashboard/widgets/:widget", to: "user_dashboard#widget"
      get "user-dashboard/lists/:list_type", to: "user_dashboard#list"
      get "user-dashboard/lists/:list_type/export", to: "user_dashboard#export"
      get "admin-dashboard", to: "jeevika_jankar_dashboard#show"
      get "admin-dashboard/filters", to: "jeevika_jankar_dashboard#filters"
      get "admin-dashboard/widgets/:widget", to: "jeevika_jankar_dashboard#widget"
      get "admin-dashboard/lists/:list_type", to: "jeevika_jankar_dashboard#list"
      get "admin-dashboard/lists/:list_type/export", to: "jeevika_jankar_dashboard#export"
      get "admin-dashboard/farmer-training-participation", to: "jeevika_jankar_dashboard#farmer_training_participation"
      get "jeevika-jankar-dashboard", to: "jeevika_jankar_dashboard#show"
      get "jeevika-jankar-dashboard/filters", to: "jeevika_jankar_dashboard#vrp_filters"
      get "jeevika-jankar-dashboard/widgets/:widget", to: "jeevika_jankar_dashboard#vrp_widget"
      get "jeevika-jankar-dashboard/lists/:list_type", to: "jeevika_jankar_dashboard#vrp_list"
      get "jeevika-jankar-dashboard/lists/:list_type/export", to: "jeevika_jankar_dashboard#vrp_export"
      get "jeevika-jankar-bills", to: "jeevika_jankar_payments#bills"
      get "jeevika-jankar-bills/:id/download", to: "jeevika_jankar_payments#download_bill"
      get "jeevika-jankar-bills/:id/invoice", to: "jeevika_jankar_payments#invoice"
      get "jeevika-jankar-bills/:id", to: "jeevika_jankar_payments#bill"
      patch "jeevika-jankar-bills/:id/send-for-approval", to: "jeevika_jankar_payments#send_bill_for_approval"
      patch "jeevika-jankar-bills/:id/approve", to: "jeevika_jankar_payments#approve_bill"
      patch "jeevika-jankar-bills/:id/reject", to: "jeevika_jankar_payments#reject_bill"
      patch "jeevika-jankar-bills/:id/return", to: "jeevika_jankar_payments#return_bill"
      get "jeevika-jankar-payments", to: "jeevika_jankar_payments#payments"
      get "jeevika-jankar-payments/export", to: "jeevika_jankar_payments#export_payments"
      get "jeevika-jankar-payment-details", to: "jeevika_jankar_payments#payment_details"
      get "jeevika-jankar-completed-payments", to: "jeevika_jankar_payments#completed_payments"
      get "sidebar-menus", to: "sidebar_menus#index"
      get "access-controls", to: "access_controls#index"
      get "access-controls/:id", to: "access_controls#show"
      get "target-mappings/recent", to: "target_mappings#recent"
      get "target-mappings/mapped-farmers", to: "target_mappings#mapped_farmers"
      get "target-mappings/mapped-farmers/export", to: "target_mappings#mapped_farmers_export"
      delete "logout", to: "sessions#destroy"

      # Jeevika Jankar (VRP) — React Native APIs; web /vrps routes unchanged
      get "jeevika-jankars/form-options", to: "jeevika_jankars#form_options"
      get "jeevika-jankars/approvals", to: "jeevika_jankar_approvals#index"
      patch "jeevika-jankars/:id/approve", to: "jeevika_jankar_approvals#approve"
      patch "jeevika-jankars/:id/return", to: "jeevika_jankar_approvals#return_record"
      patch "jeevika-jankars/:id/reject", to: "jeevika_jankar_approvals#reject"
      resources :jeevika_jankars, path: "jeevika-jankars", only: [ :index, :create, :show, :update ] do
        member do
          patch :send_for_approval
        end
      end

      # Jeevika Jankar master lookups for React clients. These routes are kept
      # separate from the existing /modules/* web screens.
      get "jeevika-jankar-types", to: "jeevika_jankar_masters#types"
      post "jeevika-jankar-types", to: "jeevika_jankar_masters#create_type"
      get "jeevika-jankar-masters/all-list", to: "jeevika_jankar_masters#all_list"
      get "jeevika-jankar-masters/states", to: "jeevika_jankar_masters#states"
      get "jeevika-jankar-masters/districts", to: "jeevika_jankar_masters#districts"
      get "jeevika-jankar-masters/blocks", to: "jeevika_jankar_masters#blocks"
      get "jeevika-jankar-masters/gram-panchayats", to: "jeevika_jankar_masters#gram_panchayats"
      get "jeevika-jankar-masters/villages", to: "jeevika_jankar_masters#villages"
      get "jeevika-jankar-masters/months", to: "jeevika_jankar_masters#months"
      get "jeevika-jankar-masters/parent-offices", to: "jeevika_jankar_masters#parent_offices"
      get "jeevika-jankar-masters/office-categories", to: "jeevika_jankar_masters#office_categories"
      get "jeevika-jankar-masters/sub-offices", to: "jeevika_jankar_masters#sub_offices"
      get "jeevika-jankar-masters/cluster-incharges", to: "jeevika_jankar_masters#cluster_incharges"

      # Farmer Target modules — React Native APIs; web /modules/* unchanged
      get "farmer-trainings/form-options", to: "farmer_trainings#form_options"
      get "farmer-trainings/form-data", to: "farmer_trainings#form_data"
      get "farmer-trainings/months", to: "farmer_trainings#months"
      get "farmer-trainings/farmers", to: "farmer_trainings#farmers"
      get "farmer-trainings/mapped-farmers", to: "farmer_trainings#mapped_farmers"
      get "farmer-trainings/:id/photos", to: "farmer_trainings#photos"
      resources :farmer_trainings, path: "farmer-trainings", only: [ :index, :create, :show, :update ]

      get "other-targets/form-options", to: "other_targets#form_options"
      get "other-targets/form-data", to: "other_targets#form_data"
      get "other-targets/farmers", to: "other_targets#farmers"
      get "other-targets/mapped-farmers", to: "other_targets#mapped_farmers"
      resources :other_targets, path: "other-targets", only: [:index, :create, :show, :update]
      get "demonstration-methods/summary", to: "demonstration_methods#summary"
      get "demonstration-methods", to: "demonstration_methods#index"

      get "seed-distribution-targets/form-options", to: "seed_distribution_targets#form_options"
      resources :seed_distribution_targets, path: "seed-distribution-targets", only: [ :index, :create, :show ]

      get "papl360-targets/form-options", to: "papl360_targets#form_options"
      resources :papl360_targets, path: "papl360-targets", only: [ :index, :create, :show ]

      get "add-farmer-forms/form-options", to: "add_farmer_forms#form_options"
      resources :add_farmer_forms, path: "add-farmer-forms", only: [ :index, :create, :show ]
    end
  end


  get    "login",  to: "sessions#new",     as: :login
  post   "login",  to: "sessions#create"
  get    "forgot-password", to: "sessions#forgot_password", as: :forgot_password
  post   "forgot-password/send-otp", to: "sessions#send_forgot_password_otp", as: :send_forgot_password_otp
  post   "forgot-password/reset", to: "sessions#reset_forgot_password", as: :reset_forgot_password
  get    "vrp-agreement", to: "sessions#agreement", as: :vrp_agreement
  post   "vrp-agreement", to: "sessions#complete_agreement"
  get    "vrp-agreements", to: "vrp_agreements#index", as: :vrp_agreements
  get    "vrp-agreements/export", to: "vrp_agreements#export", as: :export_vrp_agreements
  delete "vrp-agreements/:id", to: "vrp_agreements#destroy", as: :reset_vrp_agreement
  get    "vrp-agreements/:id", to: "vrp_agreements#show", as: :vrp_agreement_record
  get    "logout", to: "sessions#destroy", as: nil
  delete "logout", to: "sessions#destroy", as: :logout

  get  "jj-exam/login", to: "jj_exam#login", as: :jj_exam_login
  get  "jj-exam/start/:quiz_token", to: "jj_exam#login", as: :start_jj_exam
  post "jj-exam/login", to: "jj_exam#create_session"
  get  "jj-exam/qr/:token", to: "jj_exam#qr", as: :jj_exam_qr
  get  "jj-exam/take/:token", to: "jj_exam#take", as: :take_jj_exam
  post "jj-exam/take/:token", to: "jj_exam#submit", as: :submit_jj_exam
  get  "jj-exam/result/:token", to: "jj_exam#result", as: :jj_exam_result

  root "sessions#new"

  # In-app AI assistant (floating chat widget).
  get "assistant/reports", to: "assistant#reports", as: :assistant_reports
  get "assistant/summary", to: "assistant#summary", as: :assistant_summary
  post "assistant/chat", to: "assistant#chat", as: :assistant_chat

  get "dashboard", to: "modules#dashboard", as: :dashboard
  get "dashboard/filter-options", to: "modules#dashboard_filter_options", as: :dashboard_filter_options
  get "dashboard/cc-jj-work-status", to: "modules#dashboard", defaults: { work_status_list: "true" }, as: :cc_jj_work_status_list
  get "dashboard/cc-target-status", to: "modules#cc_target_status_list", as: :cc_target_status_list
  get "dashboard/demonstration-method", to: "modules#dashboard", defaults: { demonstration_list: "true" }, as: :demonstration_method_list
  get "dashboard/demonstration-method/farmers", to: "modules#demonstration_method_farmers", as: :demonstration_method_farmers
  get "dashboard/other-indicator", to: "modules#dashboard", defaults: { other_indicator_list: "true" }, as: :other_indicator_list
  get "dashboard/vrp-list/:list_type", to: "modules#vrp_dashboard_list", as: :vrp_dashboard_list
  delete "dashboard/vrp-mapped-villages/:id", to: "modules#destroy_vrp_mapped_village", as: :destroy_vrp_mapped_village
  get "dashboard/farmer-training-participation", to: "modules#farmer_training_participation", as: :farmer_training_participation
  get "dashboard/farmer-training-target-status", to: "modules#farmer_training_target_status", as: :farmer_training_target_status
  get "dashboard/weekly-activity-target-report", to: "modules#weekly_activity_target_report", as: :weekly_activity_target_report
  get "dashboard/ics-wise-farmer-report", to: "modules#ics_wise_farmer_report", as: :ics_wise_farmer_report
  get "dashboard/farmer-participation-report", to: "modules#farmer_participation_report", as: :farmer_participation_report

  # Who signed in from the mobile app, one day at a time.
  get "login-detail-by-app", to: "app_login_events#index", as: :app_login_events

  resources :users, except: [:show] do
    patch :toggle_status, on: :member
    patch :set_status, on: :member
  end

  resources :jj_quizzes, path: "jj-quizzes" do
    get :question_template, on: :collection
    post :import_questions, on: :member
    patch :publish, on: :member
    patch :archive, on: :member
    get :results, on: :member
    get :export_results, on: :member
    get :export_answers, on: :member
    delete "attempts/:attempt_id", to: "jj_quizzes#destroy_attempt", as: :destroy_attempt, on: :member
    resources :questions, controller: :jj_quiz_questions, as: :questions, except: %i[index show]
  end

  resources :afls, only: [:index, :destroy] do
    post :import, on: :collection
    delete :bulk_destroy, on: :collection
    get "import_reports/:id", action: :import_report, as: :import_report, on: :collection
  end

  resources :vrp_ics_mappings, only: [:index, :create, :destroy] do
    collection do
      get :ics_options
      get :village_options
      get :farmers
    end
  end

  resources :target_mappings, only: [:index, :create, :destroy] do
    get :vrp_mappings, on: :collection
    get :saved_farmers, on: :collection
  end

  get "farmer-farm-information", to: "farmer_farm_information#index", as: :farmer_farm_information
  post "farmer-farm-information", to: "farmer_farm_information#create"
  post "farmer-farm-information/import", to: "farmer_farm_information#import", as: :import_farmer_farm_information
  get "farmer-farm-information/export", to: "farmer_farm_information#export", as: :export_farmer_farm_information
  get "farmer-farm-information/list", to: "farmer_farm_information#list", as: :list_farmer_farm_information
  get "farmer-farm-information/ics-exit-declaration", to: "farmer_farm_information#ics_exit_declaration", as: :ics_exit_declaration_farmer_farm_information
  post "farmer-farm-information/ics-exit-declaration", to: "farmer_farm_information#create_ics_exit_declaration"
  get "farmer-farm-information/ics-exit-declaration/:id/edit", to: "farmer_farm_information#edit_ics_exit_declaration", as: :edit_ics_exit_declaration_record
  get "farmer-farm-information/ics-exit-declaration/:id", to: "farmer_farm_information#show_ics_exit_declaration", as: :ics_exit_declaration_record
  patch "farmer-farm-information/ics-exit-declaration/:id", to: "farmer_farm_information#update_ics_exit_declaration"
  delete "farmer-farm-information/ics-exit-declaration/:id", to: "farmer_farm_information#destroy_ics_exit_declaration"
  get "farmer-farm-information/farm-map", to: "farmer_farm_map_uploads#farm_map", as: :farm_map_farmer_farm_information
  get "farmer-farm-information/crop-map-session-wise", to: "farmer_farm_map_uploads#crop_map_session_wise", as: :crop_map_session_wise_farmer_farm_information
  post "farmer-farm-information/map-uploads", to: "farmer_farm_map_uploads#create", as: :farmer_farm_map_uploads
  get "farmer-farm-information/map-uploads/:id/edit", to: "farmer_farm_map_uploads#edit", as: :edit_farmer_farm_map_upload
  patch "farmer-farm-information/map-uploads/:id/set_status", to: "farmer_farm_map_uploads#set_status"
  patch "farmer-farm-information/map-uploads/:id", to: "farmer_farm_map_uploads#update", as: :farmer_farm_map_upload
  delete "farmer-farm-information/map-uploads/:id", to: "farmer_farm_map_uploads#destroy"
  resources :farm_crop_area_details, path: "farmer-farm-information/farm-crop-area-details", only: [:index, :create, :edit, :update, :destroy] do
    post :import, on: :collection
    get :export, on: :collection
    patch :set_status, on: :member
  end
  resources :seed_planting_materials, path: "farmer-farm-information/seed-planting-materials", only: [:index, :create, :edit, :update, :destroy] do
    post :import, on: :collection
    get :export, on: :collection
    patch :set_status, on: :member
  end
  resources :soil_conditioner_fertility_input_records, path: "farmer-farm-information/soil-conditioner-fertility-input-records", only: [:index, :create, :edit, :update, :destroy] do
    post :import, on: :collection
    get :export, on: :collection
    patch :set_status, on: :member
  end
  resources :on_farm_input_records, path: "farmer-farm-information/on-farm-input-records", only: [:index, :create, :edit, :update, :destroy] do
    post :import, on: :collection
    get :export, on: :collection
    patch :set_status, on: :member
  end
  resources :disease_pest_weed_management_records, path: "farmer-farm-information/disease-pest-weed-management-records", only: [:index, :create, :edit, :update, :destroy] do
    post :import, on: :collection
    get :export, on: :collection
    patch :set_status, on: :member
  end
  resources :contamination_control_records, path: "farmer-farm-information/contamination-control-records", only: [:index, :create, :edit, :update, :destroy] do
    post :import, on: :collection
    get :export, on: :collection
    patch :set_status, on: :member
  end
  resources :production_harvest_details, path: "farmer-farm-information/production-harvest-details", only: [:index, :create, :edit, :update, :destroy] do
    post :import, on: :collection
    get :export, on: :collection
    patch :set_status, on: :member
  end
  resources :post_harvest_handling_storage_records, path: "farmer-farm-information/post-harvest-handling-storage-records", only: [:index, :create, :edit, :update, :destroy] do
    post :import, on: :collection
    get :export, on: :collection
    patch :set_status, on: :member
  end
  resources :sale_records, path: "farmer-farm-information/sale-records", only: [:index, :create, :edit, :update, :destroy] do
    post :import, on: :collection
    get :export, on: :collection
    patch :set_status, on: :member
  end
  resources :dispatch_records, path: "farmer-farm-information/dispatch-records", only: [:index, :create, :edit, :update, :destroy] do
    post :import, on: :collection
    get :export, on: :collection
    patch :set_status, on: :member
  end
  get "farmer-farm-information/:id/edit", to: "farmer_farm_information#edit", as: :edit_farmer_farm_information_record
  patch "farmer-farm-information/:id/set_status", to: "farmer_farm_information#set_status"
  patch "farmer-farm-information/:id", to: "farmer_farm_information#update", as: :farmer_farm_information_record
  delete "farmer-farm-information/:id", to: "farmer_farm_information#destroy"

  resources :modules, param: :slug, only: [:show], controller: :modules do
    get :training_target_farmers, action: :training_target_farmers, on: :member
    get :seed_target_farmers, action: :seed_target_farmers, on: :member
    get :jeevika_jankar_bill_target_rows, action: :jeevika_jankar_bill_target_rows, on: :member
    post :records, action: :create, on: :member
    post :payment_details, action: :create_payment_detail, on: :member
    post :payment_details_upload, action: :upload_payment_details, on: :member
    get :payment_details_format, action: :payment_details_format, on: :member
    post :import, action: :import, on: :member
    get :export, action: :export, on: :member
    patch :bulk_update, action: :bulk_update, on: :member

    resources :records, controller: :modules, only: [:edit, :update, :destroy] do
      get :selected_farmers, on: :member
      get :export_selected_farmers, on: :member
      delete :selected_farmer, on: :member
      patch :toggle, action: :toggle_status, on: :member
      patch :set_status, action: :set_status, on: :member
      patch :send_for_approval, action: :send_bill_for_approval, on: :member
      patch :set_bill_state, action: :set_bill_state, on: :member
      patch :approve_bill, action: :approve_bill, on: :member
      patch :reject_bill, action: :reject_bill, on: :member
      patch :return_bill, action: :return_bill, on: :member
      get :download_bill, action: :download_bill, on: :member
    end
  end

  resources :vrps, only: [:index, :new, :create, :edit, :update, :show, :destroy] do
    collection do
      get :approvals
      patch :bulk_set_active
    end

    member do
      patch :set_active
      patch :send_for_approval
      patch :approve
      patch :reject
    end
  end
end
