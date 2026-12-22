require "json"
require "fileutils"
require "time"
require_relative "patron_config"

class DataStore
  # Item types the library delivers online, matched as substrings so that
  # "Online Magazine" counts as well as "eBook". Everything else, including
  # an unknown type, is treated as physical.
  DIGITAL_TYPES = ["eBook", "eAudiobook", "Digital", "Online"].freeze

  # The values the dashboard's format filter accepts. No filter means all.
  FORMATS = %w[physical digital].freeze

  def self.digital_type?(type)
    !type.nil? && DIGITAL_TYPES.any? { |digital| type.include?(digital) }
  end

  def self.digital?(item)
    digital_type?(item["type"])
  end

  attr_reader :data_dir

  def initialize(data_dir = "data")
    @data_dir = data_dir
    ensure_data_directory
    ensure_thumbnail_directory
    initialize_data_files
  end

  def save_checkouts(checkouts)
    data = {
      checkouts: checkouts,
      last_updated: Time.now.iso8601
    }
    write_json_file("checkouts.json", data)
  end

  def save_holds(holds)
    data = {
      holds: holds,
      last_updated: Time.now.iso8601
    }
    write_json_file("holds.json", data)
  end

  def get_checkouts
    read_json_file("checkouts.json")&.dig("checkouts") || []
  end

  def get_holds
    read_json_file("holds.json")&.dig("holds") || []
  end

  # `format` is "physical", "digital" or nil for everything, and `type`
  # narrows further to one item type ("DVD", "eBook"). The items and every
  # stat follow the filters, but the patron list is built from all items so a
  # patron with only digital items stays in the header under "Physical".
  # `types` counts every item by type, grouped physical/digital, for the
  # filter's chips; it ignores the filters so the other choices stay visible.
  # `waiting` keeps only checkouts another patron has on hold, which will not
  # renew; holds are dropped, since nobody can be waiting on a hold of ours.
  def get_all_data(format: nil, type: nil, waiting: false)
    checkouts_data = read_json_file("checkouts.json") || {}
    holds_data = read_json_file("holds.json") || {}

    checkouts = checkouts_data["checkouts"] || []
    holds = holds_data["holds"] || []
    shown_checkouts = filter_items(checkouts, format, type, waiting)
    shown_holds = waiting ? [] : filter_items(holds, format, type)

    {
      checkouts: sort_checkouts(shown_checkouts),
      holds: sort_holds(shown_holds),
      # Configured patrons are listed even with nothing out, or a new or
      # empty account would have no link in the header.
      stats: calculate_stats(shown_checkouts, shown_holds,
        patron_names_in(checkouts + holds) | PatronConfig.names),
      types: count_types(checkouts, holds),
      last_updated: [checkouts_data["last_updated"], holds_data["last_updated"]].compact.max
    }
  end

  def get_patron_data(patron_name, format: nil, type: nil, waiting: false)
    all_data = get_all_data

    checkouts = all_data[:checkouts].select { |item| item["patron_name"] == patron_name }
    holds = all_data[:holds].select { |item| item["patron_name"] == patron_name }
    shown_checkouts = filter_items(checkouts, format, type, waiting)
    shown_holds = waiting ? [] : filter_items(holds, format, type)

    {
      checkouts: shown_checkouts,
      holds: shown_holds,
      stats: calculate_stats(shown_checkouts, shown_holds, [patron_name]),
      types: count_types(checkouts, holds),
      patron_name: patron_name,
      last_updated: all_data[:last_updated]
    }
  end

  def log_scrape_attempt(patron_name, success, items_scraped = {}, error_message = nil)
    log_entry = {
      timestamp: Time.now.iso8601,
      patron_name: patron_name,
      success: success,
      items_scraped: items_scraped,
      error_message: error_message
    }

    log_data = read_json_file("scrape_log.json") || {"scrapes" => []}
    log_data["scrapes"] << log_entry

    # Keep only last 100 log entries
    log_data["scrapes"] = log_data["scrapes"].last(100)

    write_json_file("scrape_log.json", log_data)
  end

  def track_missing_digital_items(current_checkouts, patron_name)
    # Get the previous scrape data for comparison
    previous_data = get_patron_historical_data(patron_name)
    return unless previous_data

    # Identify digital items from previous scrapes
    previous_digital_items = previous_data.select { |item| self.class.digital?(item) }

    # Find current digital items
    current_digital_items = current_checkouts.select { |item| self.class.digital?(item) }

    # Find missing digital items (were in previous scrape but not in current)
    missing_items = previous_digital_items.reject do |prev_item|
      current_digital_items.any? { |curr_item| curr_item["item_id"] == prev_item["item_id"] }
    end

    # Log missing digital items if any are found
    if missing_items.any?
      missing_log = {
        timestamp: Time.now.iso8601,
        patron_name: patron_name,
        missing_digital_items: missing_items.map do |item|
          {
            title: item["title"],
            author: item["author"],
            type: item["type"],
            item_id: item["item_id"],
            last_seen: previous_data.first&.dig("timestamp") || "unknown"
          }
        end,
        total_current_digital: current_digital_items.length,
        total_missing: missing_items.length
      }

      save_missing_items_log(missing_log)
    end

    missing_items
  end

  def save_missing_items_log(log_entry)
    log_data = read_json_file("missing_items_log.json") || {"missing_items_events" => []}
    log_data["missing_items_events"] << log_entry

    # Keep only last 50 missing item events
    log_data["missing_items_events"] = log_data["missing_items_events"].last(50)

    write_json_file("missing_items_log.json", log_data)
  end

  def get_patron_historical_data(patron_name, days_back = 1)
    # Get the last known checkout data for a patron from previous scrapes
    log_data = read_json_file("scrape_log.json")
    return [] unless log_data && log_data["scrapes"]

    # Find the most recent successful scrape for this patron
    cutoff_time = Time.now - (days_back * 24 * 60 * 60)

    recent_scrapes = log_data["scrapes"]
      .select { |scrape| scrape["patron_name"] == patron_name && scrape["success"] }
      .select { |scrape| Time.parse(scrape["timestamp"]) > cutoff_time }
      .sort_by { |scrape| scrape["timestamp"] }
      .reverse

    return [] if recent_scrapes.empty?

    # Try to get checkout data from around that time
    # For now, we'll use the current checkout data as a baseline
    # In a future enhancement, we could store historical snapshots
    checkouts_data = read_json_file("checkouts.json")
    return [] unless checkouts_data && checkouts_data["checkouts"]

    checkouts_data["checkouts"].select { |item| item["patron_name"] == patron_name }
  end

  def get_missing_items_report
    log_data = read_json_file("missing_items_log.json")
    return [] unless log_data && log_data["missing_items_events"]

    log_data["missing_items_events"]
  end

  def get_last_scrape_time
    log_data = read_json_file("scrape_log.json")
    return nil unless log_data && log_data["scrapes"]

    last_successful_scrape = log_data["scrapes"].rfind { |scrape| scrape["success"] }
    last_successful_scrape&.dig("timestamp")
  end

  # Failed scrapes from the last 24 hours, most recent first. Pass a patron
  # name to get only that patron's failures, which is what their own page
  # shows -- another patron's login trouble is not relevant there.
  def get_recent_scrape_failures(patron_name = nil)
    log_data = read_json_file("scrape_log.json")
    return [] unless log_data && log_data["scrapes"]

    # Get scrapes from the last 24 hours
    cutoff_time = Time.now - (24 * 60 * 60)

    log_data["scrapes"]
      .reject { |scrape| scrape["success"] }
      .select { |scrape| patron_name.nil? || scrape["patron_name"] == patron_name }
      .select do |scrape|
        Time.parse(scrape["timestamp"]) > cutoff_time
    rescue
      false
      end
      .reverse # Most recent first
  end

  def get_thumbnail_path(item_id)
    File.join(@data_dir, "thumbnails", "#{item_id}.jpg")
  end

  def save_thumbnail(item_id, image_data)
    thumbnail_path = get_thumbnail_path(item_id)
    File.binwrite(thumbnail_path, image_data)
    thumbnail_path
  end

  def thumbnail_exists?(item_id)
    File.exist?(get_thumbnail_path(item_id))
  end

  def cleanup_stale_thumbnails(item_tracker, days_back = nil)
    thumbnail_dir = File.join(@data_dir, "thumbnails")
    return 0 unless Dir.exist?(thumbnail_dir)

    # Get retention period from env or use default
    days_back ||= ENV.fetch("THUMBNAIL_RETENTION_DAYS", "90").to_i
    recent_item_ids = item_tracker.get_recent_item_ids(days_back)

    deleted_count = 0
    Dir.glob(File.join(thumbnail_dir, "*.jpg")).each do |thumbnail_path|
      filename = File.basename(thumbnail_path, ".jpg")

      unless recent_item_ids.include?(filename)
        File.delete(thumbnail_path)
        deleted_count += 1
      end
    end

    deleted_count
  end

  private

  # Far-future stand-in for a date that is missing or unparseable, so those
  # items sort to the end rather than the beginning.
  UNDATED = 365 * 24 * 60 * 60

  # Breaks ties in every sort below. Without it the order of items sharing a
  # sort key is arbitrary: sort_by is not stable, and the array it works on is
  # rebuilt each scrape (each patron's items are removed and re-appended, with
  # retained-missing items added after the fresh ones), so equal-key rows could
  # swap places between scrapes for no visible reason. Due dates are dates
  # rather than timestamps and holds share queue positions, so ties are common.
  # item_id is included to stay deterministic for two copies of one title.
  def tiebreak(item)
    [item["title"].to_s, item["item_id"].to_s]
  end

  def sort_checkouts(checkouts)
    # Sort by due date (earliest first)
    checkouts.sort_by do |item|
      due = begin
        Time.parse(item["due_date"])
      rescue
        Time.now + UNDATED # Put items with invalid dates at the end (1 year from now)
      end
      [due, *tiebreak(item)]
    end
  end

  # A hold waiting to be picked up. Note "not ready" also contains "ready", so
  # this matches the whole status rather than a substring. Shared by the hold
  # sorting and the stats, so the "Ready" card and the table cannot disagree.
  def hold_ready?(item)
    status = item["status"]&.downcase&.strip || ""
    status == "ready" || status == "available"
  end

  def sort_holds(holds)
    # Separate holds into three categories
    ready_holds = []
    active_holds = []
    paused_holds = []

    holds.each do |item|
      status = item["status"]&.downcase&.strip || ""
      if hold_ready?(item)
        ready_holds << item
      elsif status == "paused"
        paused_holds << item
      else
        active_holds << item
      end
    end

    # Sort ready holds by checkout_by date (earliest deadline first)
    sorted_ready = ready_holds.sort_by do |item|
      deadline = item["checkout_by"] || item["expires_on"]
      parsed =
        if deadline
          begin
            Time.parse(deadline)
          rescue
            Time.now + UNDATED # Put items with invalid dates at the end
          end
        else
          Time.now + UNDATED # Put items without dates at the end
        end
      [parsed, *tiebreak(item)]
    end

    # Sort active not-ready holds by queue position
    sorted_active = active_holds.sort_by do |item|
      [item["queue_position"] || 999, *tiebreak(item)] # Put items without position at the end
    end

    # Sort paused holds by queue position
    sorted_paused = paused_holds.sort_by do |item|
      [item["queue_position"] || 999, *tiebreak(item)] # Put items without position at the end
    end

    # Return ready holds first, then active holds, then paused holds
    sorted_ready + sorted_active + sorted_paused
  end

  def ensure_data_directory
    FileUtils.mkdir_p(@data_dir)
  end

  def ensure_thumbnail_directory
    FileUtils.mkdir_p(File.join(@data_dir, "thumbnails"))
  end

  def initialize_data_files
    %w[checkouts.json holds.json scrape_log.json missing_items_log.json].each do |filename|
      file_path = File.join(@data_dir, filename)
      next if File.exist?(file_path)

      initial_data = case filename
      when "checkouts.json"
        {checkouts: [], last_updated: nil}
      when "holds.json"
        {holds: [], last_updated: nil}
      when "scrape_log.json"
        {scrapes: []}
      when "missing_items_log.json"
        {missing_items_events: []}
      end

      write_json_file(filename, initial_data)
    end
  end

  def read_json_file(filename)
    file_path = File.join(@data_dir, filename)
    return nil unless File.exist?(file_path)

    JSON.parse(File.read(file_path))
  rescue JSON::ParserError => e
    puts "Error parsing JSON from #{filename}: #{e.message}"
    nil
  end

  def write_json_file(filename, data)
    file_path = File.join(@data_dir, filename)
    File.write(file_path, JSON.pretty_generate(data))
  end

  def filter_items(items, format, type, waiting = false)
    items = case format
    when "digital" then items.select { |item| self.class.digital?(item) }
    when "physical" then items.reject { |item| self.class.digital?(item) }
    else items
    end
    items = items.select { |item| item["type"] == type } if type
    waiting ? items.select { |item| others_waiting?(item) } : items
  end

  # Another patron has this checkout on hold, so it will not auto-renew.
  def others_waiting?(item)
    item["people_waiting"].to_i > 0
  end

  # {"physical" => {"Book" => 3, "DVD" => 1}, "digital" => {"eBook" => 2}},
  # each group sorted by name. The counts are checkouts only; a type found
  # only on holds is listed at zero so its holds can still be filtered to.
  # Untyped items have nothing to filter on, so they are left out.
  def count_types(checkouts, holds)
    tallies = holds.map { |item| item["type"] }.compact.to_h { |type| [type, 0] }
      .merge(checkouts.map { |item| item["type"] }.compact.tally)
    FORMATS.to_h do |format|
      group = tallies.select { |type, _| (format == "digital") == self.class.digital_type?(type) }
      [format, group.sort_by { |type, _| type.downcase }.to_h]
    end
  end

  def patron_names_in(items)
    items.map { |item| item["patron_name"] }.compact.uniq
  end

  # `patron_names` decides which patrons appear, independent of any filter;
  # the counts come from the (possibly filtered) checkouts and holds.
  def calculate_stats(checkouts, holds, patron_names = patron_names_in(checkouts + holds))
    today = Date.today
    due_soon_days = ENV.fetch("DUE_SOON_DAYS", "5").to_i
    due_soon_threshold = today + due_soon_days

    items_overdue = checkouts.count do |item|
      due_date = Time.parse(item["due_date"]).to_date
      due_date < today
    rescue
      false
    end

    # Overdue items are counted as overdue, not due soon: the two counts are
    # mutually exclusive, so an item is only "due soon" if it is not yet due.
    items_due_soon = checkouts.count do |item|
      due_date = Time.parse(item["due_date"]).to_date
      due_date.between?(today, due_soon_threshold)
    rescue
      false
    end

    # Count physical vs digital items
    digital_checkouts = checkouts.count { |item| self.class.digital?(item) }
    physical_checkouts = checkouts.length - digital_checkouts

    digital_holds = holds.count { |item| self.class.digital?(item) }
    physical_holds = holds.length - digital_holds

    {
      total_checkouts: checkouts.length,
      physical_checkouts: physical_checkouts,
      digital_checkouts: digital_checkouts,
      total_holds: holds.length,
      physical_holds: physical_holds,
      digital_holds: digital_holds,
      holds_ready: holds.count { |item| hold_ready?(item) },
      items_overdue: items_overdue,
      items_due_soon: items_due_soon,
      checkouts_waiting: checkouts.count { |item| others_waiting?(item) },
      due_soon_days: due_soon_days,
      patrons: patron_names.sort,
      # Per-patron checkout counts, for the header links. A patron with only
      # holds, or nothing at all, still needs an entry, so default to zero.
      checkouts_by_patron: patron_names.to_h { |name| [name, 0] }
        .merge(checkouts.map { |item| item["patron_name"] }.compact.tally)
    }
  end
end
