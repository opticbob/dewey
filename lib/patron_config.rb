# Patrons are configured as PATRON_1_*, PATRON_2_*, ... in the environment.
# Numbering must be consecutive: the first missing PATRON_n_NAME ends the list.
module PatronConfig
  def self.all
    patrons = []
    i = 1

    while ENV["PATRON_#{i}_NAME"]
      patrons << {
        name: ENV["PATRON_#{i}_NAME"],
        username: ENV["PATRON_#{i}_USER"],
        password: ENV["PATRON_#{i}_PASS"]
      }
      i += 1
    end

    patrons
  end

  def self.names
    all.map { |patron| patron[:name] }
  end
end
