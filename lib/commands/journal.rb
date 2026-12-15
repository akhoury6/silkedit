Rbcli.command 'journal' do
  description 'Manages the journal of enemy kills'
  usage <<~USAGE
    <action>

    Actions:
      info                 List the enemies stored in silkedit, with kills needed. Does not read a save.
      info <number>...     Show only the entries with these numbers
      info <name>          Show only the entry with this name
      list                 List every journal entry with its kills, kills needed and kills left
      list incomplete      List only the entries that still need kills
      list unseen          List only the entries not yet in the journal
      update kills         Raise kills to the amount needed, for entries already in the journal
      update complete      Same as kills, and also adds entries not yet in the journal

    Groups (limit an action with --group, repeatable; default is every entry):
      base           The base game
      steelsoul      Entries only obtainable in Steel Soul mode
      seaofsorrow    The Sea of Sorrow DLC
  USAGE
  parameter :images, 'Show the image of each enemy. On by default, in terminals that support imgcat', short: :none, type: :bool, default: true
  parameter :simple, 'Show one line per enemy, without location or image', short: :none, type: :bool, default: false
  parameter :group, 'Only act on this group of entries. Repeat the flag for several groups.', short: 'g', type: :string, multi: true, permitted: %w[base steelsoul seaofsorrow]
  action do |opts, params, args, config, env|
    command = args.first
    # list and update take a second word. A bare list shows every entry.
    command = [command, args[1]].compact.join(' ') if %w[list update].include?(command)
    unless ['info', 'list', 'list incomplete', 'list unseen', 'update kills', 'update complete'].include?(command)
      Rbcli.log.error "Unknown action: #{command}" unless command.nil? || command.empty?
      # Show the same help text as `journal --help`
      ARGV.replace(%w[journal --help])
      Rbcli::Parser.parse_command
      next
    end

    if command == 'info'
      Silkedit::Cheat::SilksongJournaler.enemy_info(args[1..].join(' '), show_images: params[:images], simple: params[:simple], groups: params[:group])
      next
    end

    s = Silkedit::Savegame::SaveFile.new(:silksong, opts[:savenum])
    s.load_from_dat
    c = Silkedit::Cheat::Engine.new(s.data)

    case command
    when 'list'
      c.enemy_list(only_missing: false, show_images: params[:images], simple: params[:simple], groups: params[:group])
    when 'list incomplete'
      c.enemy_list(only_missing: true, show_images: params[:images], simple: params[:simple], groups: params[:group])
    when 'list unseen'
      c.enemy_list(only_unseen: true, show_images: params[:images], simple: params[:simple], groups: params[:group])
    when 'update complete'
      c.update_journal(should_update_kills_only: false, groups: params[:group])
      s.direct_backup
      s.save_to_dat
    when 'update kills'
      c.update_journal(should_update_kills_only: true, groups: params[:group])
      s.direct_backup
      s.save_to_dat
    else
      Rbcli.fatal "Unknown command: #{command}", exit_status: 1
    end

  end
end
