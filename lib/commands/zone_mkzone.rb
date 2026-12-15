Rbcli.command 'zone' do
  description 'Zones the character to a different respawn point'
  usage '<zone> (--(f)orce) (--(i)gnore) | info <zone>'
  parameter :list, 'Display the full list of zones to select from', type: :bool, default: false
  parameter :force, 'Force select a spawn point even when requirements are not met. Changes may be made to your savegave.', type: :bool, default: false
  parameter :ignore, 'Ignore soft requirements: select the spawn point without checking or applying them.', type: :bool, default: false
  action do |opts, params, args, config, env|
    s = Silkedit::Savegame::SaveFile.new(:silksong, opts[:savenum])
    s.load_from_dat
    c = Silkedit::Cheat::Engine.new(s.data)

    display_simple_list = lambda do |list, cols|
      max_length = list.map(&:length).max
      display_set = []
      rows = (list.length / cols.to_f).ceil
      row_idx = 0
      max_rows = rows - 1
      list.length.times do |i|
        display_set[row_idx] ||= []
        display_set[row_idx] << list[i]
        row_idx += 1
        row_idx = 0 if row_idx > max_rows
      end
      display_set.map { |row| row.map { |z| z.ljust(max_length) }.join('   ') }.join("\n")
    end

    display_detailed_zone_list = lambda do |list|
      max_shortcut_length = list.map { |zone| (zone[:shortcut] || '').length }.max
      formatter = "%-#{max_shortcut_length}s %3s %s"
      final_string = ''
      final_string << format(formatter, 'Shortcut', 'Act', 'Zone') + "\n"
      final_string << list.map { |zone| format(formatter, zone[:shortcut], zone[:min_act], zone[:slug]) }.join("\n")
      final_string
    end

    display_unmet_reqs = lambda do |list|
      show = ->(value) { value == :missing ? 'not present' : value.inspect }
      list.map { |req| "    #{req[:path]}: needs #{show.call(req[:expected])}, save has #{show.call(req[:actual])}" }.join("\n")
    end

    if args.empty? || params[:list]
      Rbcli.log.info 'Shortcuts:'
      Rbcli.log.info display_simple_list.call(c.list_shortcuts.keys, 5)
    end

    if params[:list]
      Rbcli.log.info ''
      Rbcli.log.info 'Zones:'
      Rbcli.log.info display_detailed_zone_list.call(c.list_zones)
    end

    Rbcli.exit(0) if args.empty? || params[:list]

    if args.first == 'info'
      if args[1].nil?
        Rbcli.log.error 'Must provide a zone: silkedit zone info <zone>'
        Rbcli.exit(1)
      end
      info = c.zone_info(args[1])
      if info.nil?
        Rbcli.log.warn "No information for #{args[1]}: Specified spawn point does not exist"
        Rbcli.exit(1)
      end

      flatten_reqs = lambda do |reqs, path = []|
        reqs.flat_map do |k, v|
          if v.is_a?(Hash)
            flatten_reqs.call(v, path + [k])
          elsif v.is_a?(Array) && v.first.is_a?(Hash)
            v.flat_map do |item|
              id = %w[Name SceneName ID].map { |pk| item[pk] }.compact.join(' / ')
              flatten_reqs.call(item.reject { |pk, _| %w[Name SceneName ID].include?(pk) }, path + [k, "[#{id}]"])
            end
          else
            [[(path + [k]).join('.'), v]]
          end
        end
      end
      display_reqs = lambda do |reqs, unmet|
        next '    none' if reqs.empty?
        unmet_paths = unmet.map { |req| req[:path] }
        flatten_reqs.call(reqs).map do |path, value|
          met = unmet_paths.none? { |u| path == u || path.start_with?("#{u}.") }
          "    #{path}: #{value.inspect} (#{met ? 'met'.colorize(:green) : 'not met'.colorize(:red)})"
        end.join("\n")
      end

      Rbcli.log.info "Zone:        #{info[:slug]}"
      Rbcli.log.info "Shortcut:    #{info[:shortcut] || '-'}"
      Rbcli.log.info "Type:        #{info[:type] || '-'}"
      Rbcli.log.info "Description: #{info[:description] || '-'}"
      Rbcli.log.info "Acts:        #{info[:acts].nil? ? "#{info[:min_act]} onward" : info[:acts].join(', ')}"
      Rbcli.log.info "DLC:         #{info[:dlc] || '-'}"
      Rbcli.log.info "List:        #{info[:source] == :new ? 'new (zones_new.yaml)' : 'current (zones.yaml)'}"
      Rbcli.log.info 'Spawn data:'
      Rbcli.log.info flatten_reqs.call(info[:data]).map { |path, value| "    #{path}: #{value.inspect}" }.join("\n")
      Rbcli.log.info 'Soft requirements:'
      Rbcli.log.info display_reqs.call(info[:soft_reqs], info[:unmet_soft_reqs])
      Rbcli.log.info 'Hard requirements:'
      Rbcli.log.info display_reqs.call(info[:hard_reqs], info[:unmet_hard_reqs])
      Rbcli.exit(0)
    end

    status = c.zone_to(args.first, force_soft_reqs: params[:force], enforce_min_act: !params[:force], ignore_soft_reqs: params[:ignore])
    case status
    when :no_zone
      Rbcli.log.warn "Could not zone to #{args.first}: Specified spawn point does not exist"
      Rbcli.log.info 'Did you mean one of these?'
      possible_zones = c.list_zones.select { |zone| zone[:slug].include?(args.first) || !zone[:shortcut].nil? && zone[:shortcut].include?(args.first) }
      Rbcli.log.info display_detailed_zone_list.call(possible_zones)
    when :failed_act_check
      Rbcli.log.warn "Could not zone to #{args.first.colorize(:red)}: The player is in the wrong act. Use --(f)orce to override."
    when :failed_soft_reqs
      Rbcli.log.warn "Could not zone to #{args.first.colorize(:red)}: Soft requirements not met. Use --(f)orce to apply the required changes, or --(i)gnore to zone without them."
      Rbcli.log.info display_unmet_reqs.call(c.zone_unmet_reqs(args.first, 'soft_reqs'))
    when :failed_hard_reqs
      Rbcli.log.error "Could not zone to #{args.first.colorize(:red)}: Hard requirements not met. Zoning here would cause in-game errors."
      Rbcli.log.info display_unmet_reqs.call(c.zone_unmet_reqs(args.first, 'hard_reqs'))
    when :success
      s.direct_backup
      s.save_to_dat
      Rbcli.log.info "Zoned to #{args.first.colorize(:green)}"
    else
      raise "Unknown status: #{status}"
    end
  end
end

Rbcli.command 'mkzone' do
  description 'Adds a new spawn point to the library'
  usage '<slug>'
  parameter :slug, 'The slug of the zone to add', type: :string
  parameter :act, 'Override default act detection', type: :integer
  parameter :shortcut, 'Provide a shorter slug as a shortcut for the zone', short: 'o', type: :string
  parameter :force, 'Force overwrite of existing zone', type: :bool, default: false
  action do |opts, params, args, config, env|
    if params[:slug].nil?
      Rbcli.log.error 'Must provide a zone slug'
      next
    end

    s = Silkedit::Savegame::SaveFile.new(:silksong, opts[:savenum])
    s.load_from_dat
    c = Silkedit::Cheat::Engine.new(s.data)

    status = c.save_current_zone(params[:slug], params[:shortcut], params[:act], overwrite: params[:force])

    case status
    when :badname
      Rbcli.log.error 'Invalid zone name. Zones must be formatted as: region.target'
    when :badact
      Rbcli.log.error 'Invalid act number. Act must be between 1 and 3, or leave blank for autodetection.'
    when :badshortcut
      Rbcli.log.error 'Invalid shortcut. Shortcuts must not have a period (.) in them.'
    when :success
      Rbcli.log.info "Added #{params[:slug]} to zonelist."
    else
      Rbcli.log.error "Duplicate zone found: #{status}. Use --(f)orce to overwrite."
    end
  end
end