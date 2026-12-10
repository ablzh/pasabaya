# Keep existing asset URLs and Rails model helpers. Avatars are written only
# through the authenticated multipart profile form.
scope ActiveStorage.routes_prefix do
  get "/blobs/redirect/:signed_id/*filename" => "active_storage/blobs/redirect#show", as: :rails_service_blob
  get "/blobs/proxy/:signed_id/*filename" => "active_storage/blobs/proxy#show", as: :rails_service_blob_proxy
  get "/blobs/:signed_id/*filename" => "active_storage/blobs/redirect#show"
  get "/representations/redirect/:signed_blob_id/:variation_key/*filename" => "active_storage/representations/redirect#show", as: :rails_blob_representation
  get "/representations/proxy/:signed_blob_id/:variation_key/*filename" => "active_storage/representations/proxy#show", as: :rails_blob_representation_proxy
  get "/representations/:signed_blob_id/:variation_key/*filename" => "active_storage/representations/redirect#show"
  get "/disk/:encoded_key/*filename" => "active_storage/disk#show", as: :rails_disk_service
end

{
  rails_storage_proxy: [ :rails_service_blob_proxy, :rails_blob_representation_proxy ],
  rails_storage_redirect: [ :rails_service_blob, :rails_blob_representation ]
}.each do |name, (blob_route, representation_route)|
  direct name do |model, options|
    expires_in = options.delete(:expires_in) { ActiveStorage.urls_expire_in }
    expires_at = options.delete(:expires_at)
    if model.respond_to?(:signed_id)
      route_for(blob_route, model.signed_id(expires_in: expires_in, expires_at: expires_at), model.filename, options)
    else
      signed_id = model.blob.signed_id(expires_in: expires_in, expires_at: expires_at)
      route_for(representation_route, signed_id, model.variation.key, model.blob.filename, options)
    end
  end
end

direct(:rails_blob) { |blob, options| route_for(ActiveStorage.resolve_model_to_route, blob, options) }
direct(:rails_representation) { |representation, options| route_for(ActiveStorage.resolve_model_to_route, representation, options) }
resolve("ActiveStorage::Blob") { |blob, options| route_for(:rails_blob, blob, options) }
resolve("ActiveStorage::Attachment") { |attachment, options| route_for(:rails_blob, attachment.blob, options) }
resolve("ActiveStorage::Variant", "ActiveStorage::VariantWithRecord", "ActiveStorage::Preview") do |representation, options|
  route_for(:rails_representation, representation, options)
end
