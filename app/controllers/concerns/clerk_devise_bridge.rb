# frozen_string_literal: true

# Bridges Clerk's apex-cookie SSO into Devise. When a request arrives with a
# valid Clerk session JWT belonging to a member of the Bloombilt Staff org,
# find or auto-provision the matching Devise User and call sign_in so the rest
# of the app (which authorizes via Devise + CanCanCan) sees the request as
# authenticated. Devise's password login at /users/sign_in is preserved as
# emergency access.
#
# A Clerk session the bridge turns away is remembered in clerk_rejection, so
# authenticate_user! can answer 403 instead of sending a signed-in user back to
# the Account Portal, which would send them straight back here.
module ClerkDeviseBridge
  extend ActiveSupport::Concern

  REJECTION_MESSAGES = {
    not_staff: "Your Bloombilt account isn't in the Bloombilt Staff organization.",
    clerk_unavailable: "Clerk didn't return your Bloombilt account. Reload in a minute.",
    no_email: 'Your Bloombilt account has no email address.',
    not_provisioned: "Your Bloombilt account's email isn't on the DocuSeal admin list."
  }.freeze

  included do
    before_action :sign_in_from_clerk_session, unless: :devise_controller?
  end

  private

  attr_reader :clerk_rejection

  def sign_in_from_clerk_session
    return if user_signed_in?
    # config/initializers/clerk.rb excludes the signing routes, so there's no
    # Clerk session to read on them.
    return if request.env['clerk.excluded_route']
    return unless clerk.user?

    return reject_clerk_session(:not_staff) unless ClerkStaff.member?(user_id: clerk.user_id,
                                                                      active_org_slug: clerk_active_org_slug)

    clerk_user = safe_clerk_user
    return reject_clerk_session(:clerk_unavailable) unless clerk_user

    email = primary_email(clerk_user)
    return reject_clerk_session(:no_email) unless email

    user = User.active.find_by(email: email) || provision_user_for_clerk(email, clerk_user)
    return reject_clerk_session(:not_provisioned) unless user

    sign_in(user, store: true)
  end

  def reject_clerk_session(reason)
    Rails.logger.warn("[clerk-bridge] rejected Clerk user #{clerk.user_id}: #{reason}")

    @clerk_rejection = reason
  end

  def render_clerk_rejection
    render 'errors/clerk_rejected', layout: false, formats: :html, status: :forbidden,
                                    locals: { message: REJECTION_MESSAGES.fetch(clerk_rejection) }
  end

  # The slug is a signed session claim, so this costs no API call. Don't swap in
  # clerk.organization: clerk-sdk-ruby 7.0.0 still fetches it with
  # organizations.get(org_id:), and that method only takes organization_id:.
  def clerk_active_org_slug
    clerk.session['org_slug']
  end

  def safe_clerk_user
    clerk.user
  rescue StandardError => e
    Rails.logger.warn("[clerk-bridge] reading clerk.user failed: #{e.class}: #{e.message}")
    nil
  end

  def primary_email(clerk_user)
    addresses = clerk_user.respond_to?(:email_addresses) ? clerk_user.email_addresses : nil
    first = addresses&.first
    first&.email_address.to_s.downcase.presence
  end

  def provision_user_for_clerk(email, clerk_user)
    first_name = clerk_user.respond_to?(:first_name) ? clerk_user.first_name : nil
    last_name = clerk_user.respond_to?(:last_name) ? clerk_user.last_name : nil

    User.provision_clerk_admin(email: email, first_name: first_name, last_name: last_name)
  rescue ActiveRecord::RecordInvalid, ActiveRecord::RecordNotUnique => e
    Rails.logger.warn("[clerk-bridge] provision failed for #{email}: #{e.message}")
    User.active.find_by(email: email)
  end
end
