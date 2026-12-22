require_relative "test_helper"
require "rack/test"

# Must be set before app.rb loads. Sinatra 4 enforces host authorization
# outside the test environment, and Rack::Test sends Host: example.org, so
# every request would come back 403. Locally this was masked by RACK_ENV
# being set to production in .env; CI has no .env and defaulted to
# development, where the check is active.
ENV["APP_ENV"] = "test"
ENV["RACK_ENV"] = "test"

require_relative "../app"

# app.rb requires dotenv/load, which repopulates the real credentials from the
# repo's .env. Clear them again so a test that somehow reaches the real scraper
# cannot log in to the live library.
ENV.keys.grep(/^PATRON_/).each { |k| ENV.delete(k) }
ENV["LIBRARY_URL"] = "https://library.invalid"

# Covers the concurrency guard around scrapes.
#
# /refresh used to call the scraper directly in a bare thread, bypassing the
# mutex that the scheduled runs go through, so a manual refresh landing during
# a scheduled scrape started a second concurrent login. The library logs the
# session out mid-run when that happens, which surfaced as spurious "Login
# failed" and timeout errors.
class TestAppRefresh < Minitest::Test
  include Rack::Test::Methods
  include TempDataDir

  def setup
    super
    @scraper = FakeScraper.new
    # Configured on the class, not the instance: Sinatra dups the app for every
    # request, so an instance variable set here would be replaced by the real
    # scraper on the first call -- which, when this was first written, launched
    # a browser and logged in to the live library.
    DeweyApp.reset_for_test!
    DeweyApp.data_dir = @tmp_dir
    DeweyApp.scraper_override = @scraper
    DeweyApp.scheduled = false
    @app = DeweyApp.new
  end

  def teardown
    DeweyApp.shared_item_tracker&.close
    DeweyApp.reset_for_test!
    DeweyApp.data_dir = nil
    DeweyApp.scraper_override = nil
    DeweyApp.scheduled = true
    super
  end

  attr_reader :app

  def test_health_reports_no_scrape_running_when_idle
    get "/health"

    assert_equal 200, last_response.status
    refute JSON.parse(last_response.body)["scrape_running"]
  end

  # --- rendered pages -----------------------------------------------------

  def test_stat_cards_link_to_their_tables_on_both_pages
    seed_items

    ["/", "/patron/Josh"].each do |path|
      get path

      assert_equal 200, last_response.status, "#{path} should render"
      assert_includes last_response.body, 'href="#checkouts"',
        "#{path} stat cards should link to the checkouts table"
      assert_includes last_response.body, 'href="#holds"',
        "#{path} stat cards should link to the holds table"
    end
  end

  def seed_mixed_formats
    store = DeweyApp.shared_data_store
    store.save_checkouts([
      {"item_id" => "1", "patron_name" => "Josh", "title" => "Moby-Dick",
       "due_date" => (Date.today + 7).to_s, "type" => "Book"},
      {"item_id" => "2", "patron_name" => "Josh", "title" => "Persuasion",
       "due_date" => (Date.today + 7).to_s, "type" => "eBook"}
    ])
    store.save_holds([])
  end

  def test_format_filter_narrows_both_pages
    seed_mixed_formats

    ["/", "/patron/Josh"].each do |path|
      get "#{path}?format=digital"
      assert_equal 200, last_response.status, "#{path} should render"
      assert_includes last_response.body, "Persuasion", "#{path} should show the eBook"
      refute_includes last_response.body, "Moby-Dick", "#{path} should hide the book"

      get "#{path}?format=physical"
      assert_includes last_response.body, "Moby-Dick"
      refute_includes last_response.body, "Persuasion"

      get path
      assert_includes last_response.body, "Moby-Dick"
      assert_includes last_response.body, "Persuasion"
    end
  end

  def test_books_link_to_a_storygraph_search
    store = DeweyApp.shared_data_store
    store.save_checkouts([
      {"item_id" => "1", "patron_name" => "Josh", "title" => "Moby-Dick",
       "author" => "Melville, Herman", "due_date" => (Date.today + 7).to_s, "type" => "Book"},
      {"item_id" => "2", "patron_name" => "Josh", "title" => "Jaws",
       "due_date" => (Date.today + 7).to_s, "type" => "DVD"}
    ])
    store.save_holds([
      {"item_id" => "3", "patron_name" => "Josh", "title" => "Persuasion & Pride",
       "type" => "eAudiobook"}
    ])

    get "/"
    assert_includes last_response.body,
      'href="https://app.thestorygraph.com/browse?search_term=Moby-Dick+Melville%2C+Herman"'
    assert_includes last_response.body, "search_term=Persuasion+%26+Pride"
    refute_includes last_response.body, "search_term=Jaws", "DVDs aren't on StoryGraph"
  end

  def test_an_unknown_format_shows_everything
    seed_mixed_formats

    get "/?format=vinyl"
    assert_includes last_response.body, "Moby-Dick"
    assert_includes last_response.body, "Persuasion"
  end

  def test_format_toggle_marks_the_current_choice
    seed_mixed_formats

    get "/?format=physical"
    assert_includes last_response.body, '<a href="/?format=physical" aria-current="page">Physical</a>'
    assert_includes last_response.body, '<a href="/">All</a>'

    get "/patron/Josh"
    assert_includes last_response.body, '<a href="/patron/Josh" aria-current="page">All</a>'
  end

  # Moving between patrons keeps the filter rather than resetting to All.
  def test_header_links_keep_the_format_filter
    seed_mixed_formats

    get "/?format=digital"
    assert_includes last_response.body, 'href="/patron/Josh?format=digital"'
  end

  def test_empty_filtered_page_offers_a_way_back
    seed_mixed_formats

    get "/patron/Josh?format=physical"
    refute_includes last_response.body, "no physical items"
    DeweyApp.shared_data_store.save_checkouts([])

    get "/patron/Josh?format=physical"
    assert_includes last_response.body, "Josh has no physical items right now"
  end

  def test_api_accepts_the_format_filter
    seed_mixed_formats

    get "/api/status?format=digital"
    titles = JSON.parse(last_response.body)["checkouts"].map { |i| i["title"] }
    assert_equal ["Persuasion"], titles
  end

  def test_type_chips_list_the_types_in_the_data
    seed_mixed_formats

    get "/"
    assert_includes last_response.body, 'href="/?type=Book"'
    assert_includes last_response.body, 'href="/?type=eBook"'

    # Under a format, only that format's types are offered.
    get "/?format=physical"
    assert_includes last_response.body, 'href="/?format=physical&amp;type=Book"'
    refute_includes last_response.body, "type=eBook"
  end

  def test_type_filter_narrows_the_page_and_is_kept_in_links
    seed_mixed_formats

    get "/?format=digital&type=eBook"
    assert_includes last_response.body, "Persuasion"
    refute_includes last_response.body, "Moby-Dick"
    # Choosing the current chip again goes back to the whole format.
    assert_match %r{href="/\?format=digital" aria-current="page">\s*eBook}, last_response.body
    assert_includes last_response.body, 'href="/patron/Josh?format=digital&type=eBook"'

    get "/patron/Josh?type=Book"
    assert_includes last_response.body, "Moby-Dick"
    refute_includes last_response.body, "Persuasion"
  end

  def test_a_type_nobody_has_offers_a_way_back
    seed_mixed_formats

    get "/?type=%3Cb%3EVinyl"
    assert_includes last_response.body, "No &lt;b&gt;Vinyl items right now"
    refute_includes last_response.body, "<b>Vinyl"
  end

  def test_api_accepts_the_type_filter
    seed_mixed_formats

    get "/api/status?type=Book"
    body = JSON.parse(last_response.body)
    assert_equal ["Moby-Dick"], body["checkouts"].map { |i| i["title"] }
    assert_equal({"Book" => 1}, body["types"]["physical"])
  end

  def seed_waiting
    store = DeweyApp.shared_data_store
    store.save_checkouts([
      {"item_id" => "1", "patron_name" => "Josh", "title" => "Moby-Dick",
       "due_date" => (Date.today + 7).to_s, "type" => "Book", "people_waiting" => 3},
      {"item_id" => "2", "patron_name" => "Josh", "title" => "Persuasion",
       "due_date" => (Date.today + 7).to_s, "type" => "eBook", "people_waiting" => 0}
    ])
    store.save_holds([
      {"item_id" => "3", "patron_name" => "Josh", "title" => "Middlemarch", "status" => "not ready"}
    ])
  end

  def test_others_waiting_card_toggles_the_filter_on_both_pages
    seed_waiting

    [["/", "/?waiting=1"], ["/patron/Josh", "/patron/Josh?waiting=1"]].each do |path, filtered|
      get path
      assert_includes last_response.body, "Others Waiting"
      assert_includes last_response.body, %(href="#{filtered}" class="stat-card-link"),
        "#{path} card should turn the filter on"

      get filtered
      assert_includes last_response.body, "Moby-Dick"
      refute_includes last_response.body, "Persuasion", "#{filtered} should hide unwanted checkouts"
      refute_includes last_response.body, "Middlemarch", "#{filtered} should hide holds"
      assert_includes last_response.body, %(href="#{path}" class="stat-card-link" aria-current="page"),
        "#{filtered} card should turn the filter off"
    end
  end

  # The filter composes with format and type, and survives moving around.
  def test_waiting_filter_is_kept_in_links
    seed_waiting

    get "/?format=physical&waiting=1"
    assert_includes last_response.body, 'href="/?format=digital&amp;waiting=1"'
    assert_includes last_response.body, 'href="/?format=physical&amp;type=Book&amp;waiting=1"'
    assert_includes last_response.body, 'href="/patron/Josh?format=physical&waiting=1"'
    assert_includes last_response.body, 'href="/?format=physical" class="stat-card-link" aria-current="page"'
  end

  def test_empty_waiting_page_offers_a_way_back
    seed_waiting

    get "/patron/Josh?format=digital&waiting=1"
    assert_includes last_response.body, "Josh has no checkouts with someone waiting right now"
    assert_includes last_response.body, '<a href="/patron/Josh?format=digital">Show all items</a>'
  end

  def test_api_accepts_the_waiting_filter
    seed_waiting

    get "/api/status?waiting=1"
    body = JSON.parse(last_response.body)
    assert_equal ["Moby-Dick"], body["checkouts"].map { |i| i["title"] }
    assert_empty body["holds"]

    get "/api/patron/Josh"
    assert_equal 1, JSON.parse(last_response.body)["stats"]["checkouts_waiting"]
  end

  # A patron's page shows only their own failures.
  def test_patron_page_shows_only_that_patrons_failures
    store = DeweyApp.shared_data_store
    store.log_scrape_attempt("Josh", false, {}, "josh-specific-error")
    store.log_scrape_attempt("Jett", false, {}, "jett-specific-error")

    get "/patron/Josh"
    assert_includes last_response.body, "josh-specific-error"
    refute_includes last_response.body, "jett-specific-error"

    get "/patron/Jett"
    assert_includes last_response.body, "jett-specific-error"
    refute_includes last_response.body, "josh-specific-error"
  end

  def test_dashboard_shows_every_patrons_failures
    store = DeweyApp.shared_data_store
    store.log_scrape_attempt("Josh", false, {}, "josh-specific-error")
    store.log_scrape_attempt("Jett", false, {}, "jett-specific-error")

    get "/"

    assert_includes last_response.body, "josh-specific-error"
    assert_includes last_response.body, "jett-specific-error"
  end

  # The failure list is collapsed behind a <details> so it does not push the
  # library data off the first screen.
  def test_scrape_failures_are_collapsed_by_default
    DeweyApp.shared_data_store.log_scrape_attempt("Josh", false, {}, "boom")

    get "/"

    assert_includes last_response.body, "<details class=\"alert-banner\">"
    refute_includes last_response.body, "<details class=\"alert-banner\" open"
  end

  # Timestamps are stored in the process's zone (UTC in the container), so a
  # time rendered straight from the string read hours off. The process runs in
  # the household's zone and the rendered time carries its abbreviation.
  def test_last_updated_renders_in_the_local_zone
    seed_items

    get "/"

    assert_match(/Last updated: \w+ \d+, \d{4} at \d{1,2}:\d{2} [AP]M [A-Z]{2,5}/,
      last_response.body, "timestamp should be formatted with a zone")
  end

  # 22:10 UTC is 5:10 PM US Central during daylight saving. Rendering the
  # stored string without converting would show 10:10 PM.
  def test_a_utc_timestamp_renders_as_central
    store = DeweyApp.shared_data_store
    store.save_checkouts([])
    path = File.join(@tmp_dir, "checkouts.json")
    File.write(path, JSON.generate({"checkouts" => [], "last_updated" => "2026-08-12T22:10:49+00:00"}))

    get "/"

    assert_includes last_response.body, "5:10 PM CDT"
    refute_includes last_response.body, "10:10 PM"
  end

  def test_site_title_links_to_the_dashboard
    ["/", "/patron/Josh"].each do |path|
      get path

      assert_match(/<a href="\/" class="logo">/, last_response.body,
        "#{path} title should link to the dashboard")
    end
  end

  # The control is a real anchor to #top, so it still works if the script
  # does not run; the JS only handles showing and hiding it.
  def test_back_to_top_link_is_present_with_an_anchor_target
    ["/", "/patron/Josh"].each do |path|
      get path

      assert_includes last_response.body, 'id="backToTop"', "#{path} should have the control"
      assert_includes last_response.body, 'href="#top"', "#{path} should link to the top anchor"
      assert_includes last_response.body, 'id="top"', "#{path} needs the anchor target"
    end
  end

  def test_no_failure_banner_when_there_are_no_failures
    get "/"

    # The class name also appears in the stylesheet, so assert on the element.
    refute_includes last_response.body, "<details class=\"alert-banner\""
  end

  def seed_items
    store = DeweyApp.shared_data_store
    store.save_checkouts([{
      "item_id" => "1", "patron_name" => "Josh", "title" => "Moby-Dick",
      "due_date" => (Date.today + 7).to_s, "type" => "Book"
    }])
    store.save_holds([{
      "item_id" => "h1", "patron_name" => "Josh", "title" => "Emma",
      "status" => "ready"
    }])
  end

  def test_refresh_starts_a_scrape_when_idle
    post "/refresh", {}, {"HTTP_ACCEPT" => "application/json"}

    assert_equal 202, last_response.status
    assert_equal "started", JSON.parse(last_response.body)["status"]
    @scraper.wait_for_start
    assert_equal 1, @scraper.calls
  end

  # The bug: a manual refresh during an in-flight scrape must not start a
  # second one.
  def test_refresh_is_rejected_while_a_scrape_is_running
    @scraper.block!
    post "/refresh", {}, {"HTTP_ACCEPT" => "application/json"}
    @scraper.wait_for_start

    post "/refresh", {}, {"HTTP_ACCEPT" => "application/json"}

    assert_equal 409, last_response.status
    assert_equal "already_running", JSON.parse(last_response.body)["status"]
    assert_equal 1, @scraper.calls, "the second refresh must not start a scrape"
  ensure
    @scraper.release!
  end

  def test_health_reports_a_running_scrape
    @scraper.block!
    post "/refresh", {}, {"HTTP_ACCEPT" => "application/json"}
    @scraper.wait_for_start

    get "/health"

    assert JSON.parse(last_response.body)["scrape_running"]
  ensure
    @scraper.release!
  end

  def test_refresh_works_again_after_the_previous_scrape_finishes
    @scraper.block!
    post "/refresh", {}, {"HTTP_ACCEPT" => "application/json"}
    @scraper.wait_for_start
    @scraper.release!
    @scraper.wait_for_finish
    # wait_for_finish returns from inside scrape_all_patrons' ensure, a moment
    # before run_scrape unlocks; wait for the guard itself to clear.
    wait_until { !DeweyApp.scrape_mutex.locked? }

    # The guard is released with the scrape, so a later refresh runs normally.
    post "/refresh", {}, {"HTTP_ACCEPT" => "application/json"}

    assert_equal 202, last_response.status
    @scraper.wait_for_start
    @scraper.wait_for_finish
    assert_equal 2, @scraper.calls
  end

  # The dashboard posts a plain HTML form, so a browser must still be redirected
  # rather than shown JSON.
  def test_browser_form_post_redirects
    post "/refresh", {}, {"HTTP_ACCEPT" => "text/html,application/xhtml+xml"}

    assert_equal 302, last_response.status
    assert_equal "/", URI(last_response.headers["Location"]).path
  end

  # A scrape that blows up entirely must release the lock, or every later
  # refresh would be rejected for the life of the process.
  def test_lock_is_released_when_a_scrape_raises
    @scraper.raise_error!
    post "/refresh", {}, {"HTTP_ACCEPT" => "application/json"}
    @scraper.wait_for_finish

    get "/health"
    refute JSON.parse(last_response.body)["scrape_running"],
      "a failed scrape must not leave the guard locked"
  end

  # Polls a condition rather than sleeping a fixed amount, so the tests do not
  # depend on thread scheduling.
  def wait_until(timeout = 5)
    deadline = Time.now + timeout
    sleep 0.01 until yield || Time.now > deadline
    raise "condition not met within #{timeout}s" unless yield
  end

  # Stands in for LibraryScraper, with hooks to hold a scrape open so the
  # overlap case can be tested deterministically rather than by timing.
  class FakeScraper
    attr_reader :calls

    def initialize
      @calls = 0
      @mutex = Mutex.new
      @started = Queue.new
      @finished = Queue.new
      @gate = nil
      @raise = false
    end

    def block!
      @gate = Queue.new
    end

    def release!
      @gate&.close
      @gate = nil
    end

    def raise_error!
      @raise = true
    end

    def wait_for_start(n = 1)
      n.times { Timeout.timeout(5) { @started.pop } }
    end

    def wait_for_finish
      Timeout.timeout(5) { @finished.pop }
    end

    def scrape_all_patrons
      @mutex.synchronize { @calls += 1 }
      @started << :started
      gate = @gate
      gate&.pop # blocks until release! closes the queue
      raise "boom" if @raise
      nil
    ensure
      @finished << :finished
    end
  end
end
