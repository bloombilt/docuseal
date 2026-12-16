# frozen_string_literal: true

RSpec.describe ClerkStaff do
  tenants = ->(count) { Array.new(count) { |i| "tenant-#{i}" } }

  # A real SDK pointed at a port nothing listens on, so any lookup it makes
  # fails the way it would if Clerk were down.
  let(:unreachable_clerk) { described_class.client(secret_key: 'sk_test_unreachable', server_url: 'http://127.0.0.1:1') }

  def capture_log
    io = StringIO.new
    logger = ActiveSupport::Logger.new(io)
    Rails.logger.broadcast_to(logger)
    yield
    io.string
  ensure
    Rails.logger.stop_broadcasting_to(logger)
  end

  # Page n of a user's memberships, PAGE_SIZE at a time, the way Clerk serves
  # /users/{id}/organization_memberships.
  def paged(slugs, requested_offsets = [])
    described_class.org_slug_pages do |offset|
      requested_offsets << offset
      [slugs[offset, described_class::PAGE_SIZE] || [], slugs.size]
    end
  end

  describe '.member?' do
    it 'signs in on an active staff org without asking Clerk' do
      expect(described_class.member?(user_id: 'user_1', active_org_slug: 'bloombilt-staff',
                                     sdk: unreachable_clerk)).to be(true)
    end

    [nil, 'jamal-test-co'].each do |active_org_slug|
      it "fails closed and logs when Clerk is unreachable and the active org is #{active_org_slug.inspect}" do
        verdict = nil

        log = capture_log do
          verdict = described_class.member?(user_id: 'user_1', active_org_slug:, sdk: unreachable_clerk)
        end

        expect(verdict).to be(false)
        expect(log).to include('[clerk-bridge] staff membership lookup for user_1 failed: Faraday::ConnectionFailed')
      end
    end
  end

  describe '.in_staff_org?' do
    [
      ['staff on the first page', ['bloombilt-staff', *tenants.call(7)], true],
      ['staff on the third page', [*tenants.call(250), 'bloombilt-staff'], true],
      ['staff as the last of exactly one full page', [*tenants.call(99), 'bloombilt-staff'], true],
      ['only tenant orgs across three pages', tenants.call(250), false],
      ['a slug that only contains the staff slug', ['bloombilt-staff-alumni'], false],
      ['no orgs', [], false]
    ].each do |label, slugs, expected|
      it "is #{expected} for #{label}" do
        expect(described_class.in_staff_org?(paged(slugs))).to be(expected)
      end
    end
  end

  describe '.org_slug_pages' do
    [
      ['stops after the page that holds the staff org',
       [*tenants.call(150), 'bloombilt-staff', *tenants.call(300)], [0, 100]],
      ['reads every page when the user is not staff', tenants.call(250), [0, 100, 200]],
      ['makes one request for a full single page', tenants.call(100), [0]],
      ['makes one request for no orgs', [], [0]]
    ].each do |label, slugs, expected_offsets|
      it label do
        requested_offsets = []

        described_class.in_staff_org?(paged(slugs, requested_offsets))

        expect(requested_offsets).to eq(expected_offsets)
      end
    end
  end
end
