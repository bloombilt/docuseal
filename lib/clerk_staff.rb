# frozen_string_literal: true

# Who counts as Bloombilt staff. Every Bloombilt product shares one Clerk
# instance, and a session's active org is only where it points right now:
# opening a tenant org elsewhere (admin's "Open as you", say) leaves that tenant
# active, and nothing in the fleet lets staff switch back. So the active org is
# the fast path and membership of the staff org is the answer, as in admin,
# bloomdesign and frontdesk.
module ClerkStaff
  ORG_SLUG = 'bloombilt-staff'

  # Removing someone from the staff org takes up to this long to bite here.
  # Signing out is immediate either way, since the session JWT is verified on
  # every request.
  CACHE_TTL = 60.seconds

  PAGE_SIZE = 100

  # admin measured this lookup at 200-450ms from Railway. Without these, the
  # SDK waits on Net::HTTP's 60s timeouts and retries connection errors,
  # timeouts and 5xx with backoff for up to an hour, holding a Puma thread for
  # as long as Clerk is down.
  TIMEOUT_MS = 2_000

  module_function

  def member?(user_id:, active_org_slug:, sdk: client)
    return true if active_org_slug == ORG_SLUG

    Rails.cache.fetch("clerk_staff:#{user_id}", expires_in: CACHE_TTL) do
      pages = org_slug_pages do |offset|
        page = sdk.users.get_organization_memberships(user_id:, limit: PAGE_SIZE, offset:).organization_memberships

        [page.data.map { |membership| membership.organization.slug }, page.total_count]
      end

      in_staff_org?(pages)
    end
  rescue StandardError => e
    Rails.logger.warn("[clerk-bridge] staff membership lookup for #{user_id} failed: #{e.class}: #{e.message}")

    false
  end

  def in_staff_org?(org_slug_pages)
    org_slug_pages.any? { |slugs| slugs.include?(ORG_SLUG) }
  end

  # Lazy, so a match on the first page costs one request. Paged at all so a
  # user in many tenant orgs can't push the staff org off the first page.
  def org_slug_pages
    Enumerator.new do |pages|
      offset = 0

      loop do
        slugs, total_count = yield(offset)
        pages << slugs
        offset += PAGE_SIZE

        break if offset >= total_count
      end
    end
  end

  def client(**)
    Clerk::SDK.new(timeout_ms: TIMEOUT_MS, retry_config: Clerk::Utils::RetryConfig.new(strategy: 'none'), **)
  end
end
