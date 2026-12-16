require 'nokogiri'
require 'did_you_mean'
require 'base64'
require 'io/console'

module Silkedit::Cheat
  module SilksongJournaler
    GROUPS = %w[base steelsoul seaofsorrow].freeze
    # The content each enemy belongs to, and how it is named in the lists
    DLCS = { 'base_game' => 'Base Game', 'sea_of_sorrow' => 'Sea of Sorrow' }.freeze
    # Size of the image cell of the table, in terminal cells
    IMAGE_COLS = 16
    IMAGE_ROWS = 8
    # Width of the cell holding the kill counts. Fits its longest line, "Unencountered"
    STAT_COLS = 13
    # Rows below the name: status, needed, kills and left
    TABLE_ROWS = 4
    # Below this terminal width the table is too narrow to read, and entries are shown on one line each instead
    MIN_TABLE_COLS = 80

    @enemylist = YAML.safe_load_file(File.join(Silkedit::LIBDIR, 'config', 'silksong', 'enemylist.yaml'), symbolize_names: false)
    @enemylist['playerData']['EnemyJournalKillData']['list'].each do |enemy|
      raise "Enemy #{enemy['Name']} in enemylist.yaml has an invalid Group: #{enemy['Group'].inspect}. Must be one of: #{GROUPS.join(', ')}" unless GROUPS.include?(enemy['Group'])
      raise "Enemy #{enemy['Name']} in enemylist.yaml has an invalid Dlc: #{enemy['Dlc'].inspect}. Must be one of: #{DLCS.keys.join(', ')}" unless DLCS.key?(enemy['Dlc'])
      raise "Enemy #{enemy['Name']} in enemylist.yaml has an invalid Respawning: #{enemy['Respawning'].inspect}. Must be true or false" unless [true, false].include?(enemy['Respawning'])
    end

    # Known enemies in journal order. An empty groups list means no filtering.
    def self.known_enemies(groups = [])
      groups = Array(groups)
      list = @enemylist['playerData']['EnemyJournalKillData']['list']
      list = list.select { |known_enemy| groups.include?(known_enemy['Group']) } unless groups.empty?
      list.sort_by { |known_enemy| known_enemy['Position'] }
    end

    # Shows the enemies the tool knows, in journal order and in the format of the other lists, without the columns
    # that come from a save. Reads no save. With a query it shows one entry: a number is the entry's number in the
    # list (several numbers show several entries), anything else is the enemy's name. A name that matches no entry lists the entries containing it.
    def self.enemy_info(query = nil, show_images: true, simple: false, groups: [])
      viewer = Object.new.extend(self)
      query = query.to_s.strip
      # Simple output is one line per entry, without location or image
      as_table = !simple && viewer.send(:table_fits?)
      show = lambda do |known_enemy|
        if as_table
          viewer.send(:display_enemy_table, known_enemy, nil, show_images: show_images, has_save: false)
        else
          e_number = known_enemy['Position'].to_s.rjust(3)
          e_name = known_enemy['GameName'].ljust(27).colorize(:blue).bold
          e_req = known_enemy['Record']['Kills'].to_s.rjust(4).colorize(:blue)
          Rbcli.log.info "#{e_number}.   #{e_name} Needed: #{e_req}"
        end
      end
      enemies = self.known_enemies(groups)
      if query.empty?
        enemies.each { |known_enemy| show.call(known_enemy) }
        return :success
      end

      # Several numbers, separated by spaces, show each of those entries
      if query.match?(/\A\d+(?:\s+\d+)+\z/)
        status = :success
        query.split.map(&:to_i).each do |number|
          known_enemy = enemies.find { |enemy| enemy['Position'] == number }
          if known_enemy.nil?
            Rbcli.log.warn "No information for #{number}: Enemy does not exist"
            status = :no_enemy
          else
            show.call(known_enemy)
          end
        end
        return status
      end

      search = query.downcase
      found = if query.match?(/\A\d+\z/)
                enemies.find { |known_enemy| known_enemy['Position'] == query.to_i }
              else
                enemies.find { |known_enemy| known_enemy['GameName'].downcase == search }
              end
      unless found.nil?
        show.call(found)
        return :success
      end

      Rbcli.log.warn "No information for #{query}: Enemy does not exist"
      possible_enemies = enemies.select { |known_enemy| known_enemy['GameName'].downcase.include?(search) }
      # Nothing contains the text: fall back to names spelled almost like it
      if possible_enemies.empty?
        close = DidYouMean::SpellChecker.new(dictionary: enemies.map { |known_enemy| known_enemy['GameName'].downcase }).correct(search)
        possible_enemies = enemies.select { |known_enemy| close.include?(known_enemy['GameName'].downcase) }
      end
      unless possible_enemies.empty?
        Rbcli.log.info 'Did you mean one of these?'
        possible_enemies.each { |known_enemy| show.call(known_enemy) }
      end
      :no_enemy
    ensure
      viewer&.send(:close_table)
    end

    def update_journal(should_update_kills_only: true, groups: [])
      Rbcli.log.info 'Applying ', 'JOURNAL'
      enemies = Silkedit::Cheat::SilksongJournaler.known_enemies(groups)
      # Enemies that do not respawn exist in a fixed number, so their kills are only raised, and they are only added, on request. Asked once, for all of them.
      fixed_count = enemies.count do |known_enemy|
        player_enemy = @data['playerData']['EnemyJournalKillData']['list'].find { |i| i['Name'] == known_enemy['Name'] }
        next false if known_enemy['Respawning']
        player_enemy.nil? ? !should_update_kills_only : player_enemy['Record']['Kills'] < known_enemy['Record']['Kills']
      end
      # y raises all of them, n none of them, and p prompts again at each one
      fixed_answer = if fixed_count.zero?
                       'n'
                     else
                       fixed_text = fixed_count == 1 ? 'enemy that does not respawn is incomplete' : 'enemies that do not respawn, such as bosses, are incomplete'
                       Silkedit::Sys.choose("#{fixed_count.to_s.colorize(:red)} #{fixed_text}. Update these as well? y = all, n = none, p = prompt for each", %w[y n p])
                     end
      enemies.each do |known_enemy|
        sleep 0.01
        player_enemy = @data['playerData']['EnemyJournalKillData']['list'].find { |i| i['Name'] == known_enemy['Name'] }
        self.display_enemy(known_enemy, player_enemy)
        if player_enemy.nil?
          if should_update_kills_only
            Rbcli.log.info "    Not Seen. Skipping.".colorize(:grey)
          elsif !known_enemy['Respawning'] && fixed_answer != 'y' && !(fixed_answer == 'p' && Silkedit::Sys.yes_no?("    #{known_enemy['GameName'].colorize(:blue)} does not respawn. Add to journal with #{known_enemy['Record']['Kills'].to_s.colorize(:green)} #{known_enemy['Record']['Kills'] == 1 ? 'kill' : 'kills'}?"))
            Rbcli.log.info "    Does not respawn. Skipping.".colorize(:grey)
          else
            new_entry = {
              'Name' => known_enemy['Name'],
              'Record' => {
                'Kills' => known_enemy['Record']['Kills'],
                'HasBeenSeen' => false
              } }
            @data['playerData']['EnemyJournalKillData']['list'].append(new_entry)
            Rbcli.log.info "    Added to journal.".colorize(:magenta)
          end
        elsif player_enemy['Record']['Kills'] < known_enemy['Record']['Kills']
          unless known_enemy['Respawning'] || fixed_answer == 'y'
            unless fixed_answer == 'p' && Silkedit::Sys.yes_no?("    #{known_enemy['GameName'].colorize(:blue)} does not respawn. Set kills from #{player_enemy['Record']['Kills'].to_s.colorize(:red)} to #{known_enemy['Record']['Kills'].to_s.colorize(:green)}?")
              Rbcli.log.info "    Does not respawn. Skipping.".colorize(:grey)
              next
            end
          end
          player_enemy['Record']['Kills'] = known_enemy['Record']['Kills']
          player_enemy['Record']['HasBeenSeen'] = true
          Rbcli.log.info "    Updated kills.".colorize(:cyan)
        else
          Rbcli.log.info "    Already Completed.".colorize(:green)
        end
      end
    end

    def enemy_list(only_missing: false, only_unseen: false, show_images: true, simple: false, groups: [])
      Silkedit::Cheat::SilksongJournaler.known_enemies(groups).each do |known_enemy|
        player_enemy = @data['playerData']['EnemyJournalKillData']['list'].find { |i| i['Name'] == known_enemy['Name'] }
        left = player_enemy.nil? ? known_enemy['Record']['Kills'] : known_enemy['Record']['Kills'] - player_enemy['Record']['Kills']
        left = 0 if left < 0
        next if only_missing && left <= 0
        next if only_unseen && !player_enemy.nil?
        # Simple output is one line per entry, without location or image
        if !simple && self.table_fits?
          self.display_enemy_table(known_enemy, player_enemy, show_images: show_images)
        else
          self.display_enemy(known_enemy, player_enemy)
        end
      end
    ensure
      self.close_table
    end

    private

    def display_enemy(known_enemy, player_enemy)
      left = player_enemy.nil? ? known_enemy['Record']['Kills'] : known_enemy['Record']['Kills'] - player_enemy['Record']['Kills']
      left = 0 if left < 0
      e_complete = left <= 0 ? '*'.colorize(:cyan) : ' '
      e_number = known_enemy['Position'].to_s.rjust(3)
      e_name = known_enemy['GameName'].ljust(27).colorize(:blue).bold
      e_seen = player_enemy.nil? ? 'N'.colorize(:red) : 'Y'.colorize(:green)
      e_respawns = known_enemy['Respawning'] ? 'Y'.colorize(:green) : 'N'.colorize(:red)
      e_kills = (player_enemy.nil? ? 0 : player_enemy['Record']['Kills']).to_s.rjust(4).colorize(:green)
      e_req = known_enemy['Record']['Kills'].to_s.rjust(4).colorize(:blue)
      e_need = left.to_s.rjust(4).colorize(left <= 0 ? :cyan : :red)
      Rbcli.log.info "#{e_number}. #{e_complete} #{e_name} Seen?  #{e_seen}  Respawns?  #{e_respawns}  Kills: #{e_kills} Needed: #{e_req} Left: #{e_need}"
    end

    # Width to draw the table at
    def terminal_columns
      columns = begin
                  $stdout.tty? ? IO.console.winsize.last.to_i : 0
                rescue StandardError
                  0
                end
      columns = 100 unless columns.positive?
      [columns, 160].min
    end

    def table_fits?
      self.terminal_columns >= MIN_TABLE_COLS
    end

    # Images are drawn with the inline image protocol that imgcat uses, so they need imgcat's terminal
    def inline_images_supported?
      @inline_images_supported = $stdout.tty? && system('which imgcat > /dev/null 2>&1') if @inline_images_supported.nil?
      @inline_images_supported
    end

    # The line under the last entry of a table
    def close_table
      return unless @table_open
      $stdout.puts '─' * self.terminal_columns
      @table_open = false
    end

    def wrap_text(text, width)
      lines = []
      text.to_s.split.each do |word|
        if lines.empty? || lines.last.length + 1 + word.length > width
          lines << word
        else
          lines.last << ' ' << word
        end
      end
      lines
    end

    # One entry as a table: name and whether it respawns on top, then the kill counts beside where it is found.
    # Where images can be drawn, and unless turned off, the image sits in a cell on the left. Without a save, only the kills needed are shown.
    def display_enemy_table(known_enemy, player_enemy, show_images: true, has_save: true)
      width = self.terminal_columns
      image = show_images && self.inline_images_supported? ? self.enemy_image_path(known_enemy['GameName']) : nil
      # With an image, every line starts to the right of the image cell, after a border
      edge = image ? '│ ' : ''
      inner = width - (image ? IMAGE_COLS + 1 + edge.length : 0)

      needed = known_enemy['Record']['Kills']
      kills = player_enemy.nil? ? 0 : player_enemy['Record']['Kills']
      left = [needed - kills, 0].max
      complete = has_save && left <= 0

      title = "#{known_enemy['Position']}. #{known_enemy['GameName']}"
      respawns = known_enemy['Respawning'] ? 'Respawns' : 'Does not respawn'
      gap = [inner - title.length - respawns.length, 1].max
      lines = ["#{edge}#{title.colorize(:blue).bold}#{' ' * gap}#{respawns.colorize(known_enemy['Respawning'] ? :green : :red)}"]
      lines << (image ? "├#{'─' * (inner + 1)}" : '─' * inner)

      stat = ->(label, value, color) { "#{label.ljust(STAT_COLS - 4)}#{value.to_s.rjust(4).colorize(color)}" }
      # The first row is the entry's status in the save, then its counts
      stats = []
      if has_save
        status = if player_enemy.nil?
                   'Unencountered'.ljust(STAT_COLS).colorize(:red)
                 elsif complete
                   'Complete'.ljust(STAT_COLS).colorize(:cyan)
                 else
                   'Incomplete'.ljust(STAT_COLS).colorize(:magenta)
                 end
        stats << status
      end
      stats << stat.call('Needed', needed, :blue)
      stats << stat.call('Kills', kills, :green) if has_save
      stats << stat.call('Left', left, left <= 0 ? :cyan : :red) if has_save
      # The location starts with the content the enemy belongs to, in its own color
      dlc = DLCS[known_enemy['Dlc']]
      location = self.wrap_text([dlc, known_enemy['Location']].reject { |part| part.to_s.empty? }.join(' | '), inner - STAT_COLS - 3).map { |line| line.colorize(:yellow) }
      # The divider after it is left uncolored, like the table's other dividers
      first_line = location[0].uncolorize[dlc.length..].sub(/\A \| /, '')
      location[0] = first_line.empty? ? dlc.colorize(:light_blue) : "#{dlc.colorize(:light_blue)} | #{first_line.colorize(:yellow)}"
      # At least TABLE_ROWS rows, and more only when the location text needs them
      [TABLE_ROWS, stats.length, location.length].max.times do |row|
        lines << "#{edge}#{stats[row] || ' ' * STAT_COLS} │ #{location[row]}".rstrip
      end
      lines << edge.rstrip while image && lines.length < IMAGE_ROWS

      $stdout.puts '─' * width
      if image
        # Make room first so that nothing scrolls while drawing, draw the image, then come back up and write beside it
        $stdout.print "\n" * lines.length, "\e[#{lines.length}A", "\e7"
        $stdout.print "\e]1337;File=inline=1;width=#{IMAGE_COLS};height=#{IMAGE_ROWS};preserveAspectRatio=1:#{Base64.strict_encode64(File.binread(image))}\a"
        $stdout.print "\e8"
        lines.each { |line| $stdout.print "\e[#{IMAGE_COLS + 2}G", line, "\n" }
      else
        lines.each { |line| $stdout.puts line }
      end
      @table_open = true
    end

    # The enemy's image file, fetched once and then kept. Nil when there is none.
    def enemy_image_path(name)
      enemy_name = name.gsub(' ', '_')
      enemy_image_directory = File.join(Silkedit::LIBDIR, 'images', 'silksong')
      option_1 = File.join(enemy_image_directory, "#{enemy_name}.png")
      option_2 = File.join(enemy_image_directory, "#{enemy_name}_(Silksong).png")
      return option_1 if File.exist?(option_1)
      return option_2 if File.exist?(option_2)
      return option_1 if self.get_large_enemy_image(enemy_name, option_1)
      return option_2 if self.get_large_enemy_image("#{enemy_name}_(Silksong)", option_2)
      nil
    end

    def get_large_enemy_image(enemy_name, desired_filename)
      begin
        # Loaded here, not at startup: fetching over HTTPS pulls in OpenSSL, which nothing else in silkedit needs.
        require 'open-uri'
        page_url = "https://hollowknight.wiki/w/#{enemy_name}"
        html = URI.open(page_url, 'User-Agent' => 'Ruby/Nokogiri').read
        doc = Nokogiri::HTML(html)
        img = doc.at_css('img.pi-image-thumbnail')
        return false unless img

        raw = img['src'] || img['data-src'] || img['srcset']
        return false unless raw && !raw.strip.empty?

        raw = raw.split(',').first.split(/\s+/).first
        image_url = if raw.start_with?('//')
                      "https:#{raw}"
                    elsif raw =~ %r{\Ahttps?://}
                      raw
                    else
                      URI.join(page_url, raw).to_s
                    end
        URI.open(image_url, 'rb', 'User-Agent' => 'Ruby/Nokogiri') do |image_io|
          FileUtils.mkdir_p(File.dirname(desired_filename)) unless File.directory?(File.dirname(desired_filename))
          File.open(desired_filename, 'wb') do |file|
            IO.copy_stream(image_io, file)
          end
        end
        return true
      rescue StandardError, LoadError => _e
        # LoadError covers a Ruby whose OpenSSL cannot be loaded: no image is fetched, and the caller carries on.
        return false
      end
    end

  end
end