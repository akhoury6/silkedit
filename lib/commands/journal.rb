Rbcli.command 'journal' do
  description 'Manages the journal of enemy kills'
  usage <<~USAGE
    <action>

    Actions:
      listall        List every journal entry with its kills, kills needed and kills left
      listmissing    List only the entries that still need kills
      killsonly      Raise kills to the amount needed, for entries already in the journal
      complete       Same as killsonly, and also adds entries not yet in the journal

    Groups (limit an action with --group, repeatable; default is every entry):
      base           The base game
      steelsoul      Entries only obtainable in Steel Soul mode
      seaofsorrow    The Sea of Sorrow DLC
  USAGE
  parameter :showimages, 'Show images of the enemies', short: 'i', type: :bool, default: false
  parameter :group, 'Only act on this group of entries. Repeat the flag for several groups.', short: 'g', type: :string, multi: true, permitted: %w[base steelsoul seaofsorrow]
  action do |opts, params, args, config, env|
    command = args.first
    unless %w[listall listmissing complete killsonly].include?(command)
      Rbcli.log.error "Unknown action: #{command}" unless command.nil? || command.empty?
      # Show the same help text as `journal --help`
      ARGV.replace(%w[journal --help])
      Rbcli::Parser.parse_command
      next
    end

    s = Silkedit::Savegame::SaveFile.new(:silksong, opts[:savenum])
    s.load_from_dat
    c = Silkedit::Cheat::Engine.new(s.data)

    case command
    when 'listall'
      c.enemy_list(only_missing: false, show_images: params[:showimages], groups: params[:group])
    when 'listmissing'
      c.enemy_list(only_missing: true, show_images: params[:showimages], groups: params[:group])
    when 'complete'
      c.update_journal(should_update_kills_only: false, groups: params[:group])
      s.direct_backup
      s.save_to_dat
    when 'killsonly'
      c.update_journal(should_update_kills_only: true, groups: params[:group])
      s.direct_backup
      s.save_to_dat
    else
      Rbcli.fatal "Unknown command: #{command}", exit_status: 1
    end

  end
end