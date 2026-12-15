require 'yaml'

module Silkedit::Cheat
  module SilksongCheats
    @cheatdata = YAML.safe_load_file(File.join(Silkedit::LIBDIR, 'config', 'silksong', 'cheatdata.yaml'), symbolize_names: false)
    @cheatdata['cheats'].each do |cheat, cht_data|
      next if self.instance_methods.include?(cheat.to_sym)
      self.define_method(cheat.to_sym) do
        Rbcli.log.info "Applying cheat #{cheat}", 'CHEATS'
        Silkedit::Cheat.merge_cheat(@data, cht_data, should_merge_arrays: true)
      end
    end

    def unkill
      Rbcli.log.info 'Reviving from death', 'CHEATS'
      if @data['playerData']['permadeathMode'] == 2
        @data['playerData']['permadeathMode'] = 1
      end
      @data['playerData']['geo'] += @data['playerData']['HeroCorpseMoneyPool']
      @data['playerData']['HeroDeathScenePos'] = { 'x' => 0.0, 'y' => 0.0 }
      @data['playerData']['HeroDeathSceneSize'] = { 'x' => 0.0, 'y' => 0.0 }
      @data['playerData']['HeroCorpseType'] = 0
      @data['playerData']['HeroCorpseMoneyPool'] = 0
      @data['playerData']['IsSilkSpoolBroken'] = false
      @data['playerData'].delete('HeroCorpseMarkerGuid')
      @data['playerData'].delete('HeroCorpseScene')
      :success
    end

    # Puts the player in the cell in The Slab as the game does on capture: cloakless, with rosaries and shards held
    # in the temporary stores until the cloak is won back. Refused on a save that has already been to The Slab or
    # met the cloak battle, and on one that is already cloakless (the stores would be overwritten).
    def capture
      pd = @data['playerData']
      return :failed_hard_reqs if pd['visitedSlab'] || pd['slab_cloak_battle_encountered'] || pd['slab_cloak_battle_completed']
      return :failed_hard_reqs if pd['CurrentCrestID'] == 'Cloakless'

      Rbcli.log.info 'Getting captured and caged in The Slab', 'CHEATS'
      pd['TempGeoStore'] = pd['TempGeoStore'].to_i + pd['geo']
      pd['geo'] = 0
      pd['TempShellShardStore'] = pd['TempShellShardStore'].to_i + pd['ShellShards']
      pd['ShellShards'] = 0
      pd['silk'] = 0
      pd['PreviousCrestID'] = pd['CurrentCrestID']
      pd['CurrentCrestID'] = 'Cloakless'
      unless pd['ToolEquips']['savedData'].find { |e| e['Name'] == 'Cloakless' }
        cheatdata = Silkedit::Cheat::SilksongCheats.module_eval { @cheatdata }
        pd['ToolEquips']['savedData'].append(cheatdata['reference']['cloakless']['playerData']['ToolEquips']['savedData'].first.dup)
      end
      pd['atBench'] = false
      pd['respawnScene'] = 'Slab_03'
      pd['mapZone'] = 7
      pd['extraRestZone'] = 0
      pd['respawnMarkerName'] = 'Caged Respawn Marker'
      pd['respawnType'] = 0
      :success
    end

    def refresh
      self.max_shards
      self.max_liquids
    end

    def max_everything
      backup_data = @data.dup
      result = %w[
        all_health_masks
        all_silk_spools
        all_weapon_upgrades
        all_toolkits_and_pouches
        all_abilities
        all_crests
        all_crest_unlocks
        all_eva_upgrades
        all_spells
        all_tools
        max_liquids
        give_consumables
        max_rosaries
        max_shards
      ].map { |cht| self.send(cht.to_sym) }
      if result.all?(:success)
        :success
      else
        @data = backup_data
        result.reject { |r| r == :success }.first
      end
    end

    def max_shards
      Rbcli.log.info 'Applying cheat max_shards', 'CHEATS'
      @data['playerData']['ShellShards'] = 400 + (@data['playerData']['ToolPouchUpgrades'] || 0) * 100
      :success
    end

    def max_liquids
      Rbcli.log.info 'Applying cheat max_liquids', 'CHEATS'
      cheatdata = Silkedit::Cheat::SilksongCheats.module_eval { @cheatdata }
      # Only refill liquids whose tool has been obtained, so the cheat never grants new ones
      owned_tools = (@data.dig('playerData', 'Tools', 'savedData') || [])
        .select { |tool| tool.dig('Data', 'IsUnlocked') }
        .map { |tool| tool['Name'] }
      liquids = cheatdata['reference']['max_liquids']['data']['playerData']['ToolLiquids']['savedData']
        .select { |liquid| owned_tools.include?(liquid['Name']) }
      return :success if liquids.empty?
      Silkedit::Cheat.merge_cheat(
        @data,
        { 'data' => { 'playerData' => { 'ToolLiquids' => { 'savedData' => liquids } } } },
        should_merge_arrays: true
      )
    end

    # Earlier versions an upgraded crest takes its tools and opened slots from, nearest first
    CREST_UPGRADE_SOURCES = {
      'Hunter_v2' => %w[Hunter],
      'Hunter_v3' => %w[Hunter_v2 Hunter],
      'Seafarer_v2' => %w[Seafarer]
    }.freeze
    # The final version an equipped crest is moved up to
    CREST_FINAL_VERSIONS = { 'Hunter' => 'Hunter_v3', 'Hunter_v2' => 'Hunter_v3', 'Seafarer' => 'Seafarer_v2' }.freeze

    # Copies of the empty slot layouts, so the save never shares objects with the reference data
    def self.crest_slot_layout(crest_name)
      crest = @cheatdata['reference']['full_crests']['playerData']['ToolEquips']['savedData'].find { |c| c['Name'] == crest_name }
      slots = crest&.dig('Data', 'Slots')
      slots.nil? ? nil : Marshal.load(Marshal.dump(slots))
    end

    # Gives the named crests to a save, and moves an equipped crest up to its final version among them.
    # A crest the save already has, unlocked and with slots, is left exactly as it is. An upgraded crest that is
    # missing takes its slots and tools from the version before it, as the game does.
    def self.grant_crests(playerdata, names)
      playerdata['ToolEquips'] ||= {}
      saved = (playerdata['ToolEquips']['savedData'] ||= [])
      has_slots = ->(crest) { !crest.nil? && !(crest.dig('Data', 'Slots') || []).empty? }
      names.each do |name|
        crest = saved.find { |c| c['Name'] == name }
        saved << (crest = { 'Name' => name }) if crest.nil?
        data = crest['Data'] || {}
        next if has_slots.call(crest) && data['IsUnlocked']

        # Only a crest without slots is filled in. Slots and tools of crests already in the save are kept.
        unless has_slots.call(crest)
          source = (CREST_UPGRADE_SOURCES[name] || [])
            .map { |source_name| saved.find { |c| c['Name'] == source_name } }
            .find { |c| has_slots.call(c) && c.dig('Data', 'IsUnlocked') }
          slots = source.nil? ? self.crest_slot_layout(name) : Marshal.load(Marshal.dump(source['Data']['Slots']))
          data = { 'IsUnlocked' => true, 'Slots' => slots || [] }.merge(data.reject { |k, _v| %w[IsUnlocked Slots].include?(k) })
        end
        data['IsUnlocked'] = true
        data['DisplayNewIndicator'] = false
        crest['Data'] = data
      end
      # Only the equipped crest moves up. The game leaves the previous crest as it was.
      final = CREST_FINAL_VERSIONS[playerdata['CurrentCrestID']]
      playerdata['CurrentCrestID'] = final if names.include?(final)
    end

    def all_crests
      cheatdata = Silkedit::Cheat::SilksongCheats.module_eval { @cheatdata }
      Rbcli.log.info 'Applying cheat all_crests', 'CHEATS'
      names = cheatdata['reference']['all_crests']['data']['playerData']['ToolEquips']['savedData'].map { |ref| ref['Name'] }
      Silkedit::Cheat::SilksongCheats.grant_crests(@data['playerData'], names)
      :success
    end

    # Everything Eva gives: the two extra tool slots and both upgrades of the Hunter crest, leaving her bound as she is
    # after the last one. Tools already in the extra slots and crests already in the save are kept.
    def all_eva_upgrades
      cheatdata = Silkedit::Cheat::SilksongCheats.module_eval { @cheatdata }
      Rbcli.log.info 'Applying cheat all_eva_upgrades', 'CHEATS'
      pd = @data['playerData']
      data = Marshal.load(Marshal.dump(cheatdata['cheats']['all_eva_upgrades']['data']))
      extras = data['playerData'].delete('ExtraToolEquips')['savedData']
      Silkedit::Cheat.merge_hash(@data, data, should_merge_arrays: true)
      pd['ExtraToolEquips'] ||= {}
      saved = (pd['ExtraToolEquips']['savedData'] ||= [])
      extras.each { |extra| saved << extra unless saved.any? { |e| e['Name'] == extra['Name'] } }
      Silkedit::Cheat::SilksongCheats.grant_crests(pd, %w[Hunter Hunter_v2 Hunter_v3])
      :success
    end

    def all_crest_unlocks
      Rbcli.log.info 'Applying cheat all_crest_unlocks', 'CHEATS'
      @data['playerData']['ToolEquips']['savedData'].each do |crest|
        crest['Data'] = {} if crest['Data'].nil?
        if crest['Data']['Slots'].nil? || crest['Data']['Slots'].empty?
          slots = Silkedit::Cheat::SilksongCheats.crest_slot_layout(crest['Name'])
          next if slots.nil?
          crest['Data']['Slots'] = slots
        end
        crest['Data']['Slots'].each { |slot| slot['IsUnlocked'] = true }
      end
      :success
    end

    def max_tool_uses
      Rbcli.log.info 'Applying cheat max_tool_uses', 'CHEATS'
      reference = Silkedit::Cheat::SilksongCheats.module_eval { @cheatdata }['reference']['max_tool_uses']
      # Only tools already obtained are refilled, so the cheat never grants new ones
      (@data.dig('playerData', 'Tools', 'savedData') || []).each do |tool|
        next unless tool.dig('Data', 'IsUnlocked')
        if reference['tools'].include?(tool['Name'])
          tool['Data']['AmountLeft'] = reference['amount']
        elsif reference['single_charge_tools'].include?(tool['Name'])
          tool['Data']['AmountLeft'] = reference['single_charge_amount']
        end
      end
      :success
    end
    
    def overcharge_tools
      Rbcli.log.info "Applying cheat overcharge_tools", 'CHEATS'
      @data['playerData']['Tools']['savedData'].each do |tool|
        tool['Data']['AmountLeft'] = 1000
      end
      :success
    end

    def toggle_map_reveal
      @data['playerData']['mapAllRooms'] = !@data['playerData']['mapAllRooms']
      Rbcli.log.info "Full map reveal is #{@data['playerData']['mapAllRooms'] ? 'enabled' : 'disabled'}", 'CHEATS'
      :success
    end

    def toggle_flea_reveal
      flea_keys = @data['playerData'].keys.select { |k| k.start_with?('hasPinFlea') }
      is_enabled = flea_keys.all? { |k| @data['playerData'][k] }
      flea_keys.each { |k| @data['playerData'][k] = !is_enabled }
      Rbcli.log.info "Flea locations are #{is_enabled ? 'hidden' : 'revealed'} on map", 'CHEATS'
      :success
    end

    def toggle_cloakless
      if @data['playerData']['CurrentCrestID'] != 'Cloakless'
        Rbcli.log.info 'Going cloakless', 'CHEATS'
        @data['playerData']['TempGeoStore'] = @data['playerData']['geo']
        @data['playerData']['geo'] = 0
        @data['playerData']['TempShellShardStore'] = @data['playerData']['ShellShards']
        @data['playerData']['ShellShards'] = 0
        @data['playerData']['PreviousCrestID'] = @data['playerData']['CurrentCrestID']
        @data['playerData']['CurrentCrestID'] = 'Cloakless'
        @data['playerData']['slab_cloak_battle_encountered'] = false
        @data['playerData']['slab_cloak_battle_completed'] = false
        unless @data['playerData']['ToolEquips']['savedData'].find { |e| e['Name'] == 'Cloakless' }
          cheatdata = Silkedit::Cheat::SilksongCheats.module_eval { @cheatdata }
          @data['playerData']['ToolEquips']['savedData'].append(cheatdata['reference']['cloakless']['playerData']['ToolEquips']['savedData'].first)
        end
      else
        Rbcli.log.info 'Recovering cloak', 'CHEATS'
        @data['playerData']['geo'] = @data['playerData']['TempGeoStore']
        @data['playerData']['TempGeoStore'] = 0
        @data['playerData']['ShellShards'] = @data['playerData']['TempShellShardStore']
        @data['playerData']['TempShellShardStore'] = 0
        @data['playerData']['CurrentCrestID'] = @data['playerData']['PreviousCrestID']
        @data['playerData']['PreviousCrestID'] = 'Cloakless'
        # @data['playerData']['slab_cloak_battle_encountered'] = true
        # @data['playerData']['slab_cloak_battle_completed'] = true
      end
      :success
    end

    # Puts the Witch's curse on, or takes the Cursed crest off again. Turning it on sets what the game records when the
    # curse is gained. Turning it off only changes the equipped crest back: the curse, its memory and its quest stay
    # completed. Refused while cloakless, since both use the equipped crest.
    def toggle_curse
      pd = @data['playerData']
      return :failed_hard_reqs if pd['CurrentCrestID'] == 'Cloakless'

      if pd['CurrentCrestID'] != 'Cursed'
        Rbcli.log.info 'Gaining the curse', 'CHEATS'
        previous = pd['CurrentCrestID']
        cheatdata = Silkedit::Cheat::SilksongCheats.module_eval { @cheatdata }
        quest = pd['QuestCompletionData']['savedData'].find { |q| q['Name'] == 'Wood Witch Curse' }
        quest_seen = quest&.dig('Data', 'HasBeenSeen')
        Silkedit::Cheat.merge_hash(@data, Marshal.load(Marshal.dump(cheatdata['reference']['curse'])), should_merge_arrays: true)
        # A quest entry already in the save keeps its seen state
        pd['QuestCompletionData']['savedData'].find { |q| q['Name'] == 'Wood Witch Curse' }['Data']['HasBeenSeen'] = quest_seen unless quest_seen.nil?
        pd['PreviousCrestID'] = previous
      else
        Rbcli.log.info 'Taking off the Cursed crest', 'CHEATS'
        unlocked = pd['ToolEquips']['savedData'].select { |c| c.dig('Data', 'IsUnlocked') }.map { |c| c['Name'] }
        restore = pd['PreviousCrestID']
        restore = %w[Hunter_v3 Hunter_v2 Hunter].find { |c| unlocked.include?(c) } unless unlocked.include?(restore)
        return :failed_hard_reqs if restore.nil?
        pd['CurrentCrestID'] = restore
        pd['PreviousCrestID'] = 'Cursed'
      end
      :success
    end

    def toggle_permadeath_mode
      toggle = @data['playerData']['permadeathMode'] == 0
      Rbcli.log.info "Toggling permadeath mode #{toggle ? 'ON' : 'OFF'}", 'CHEATS'
      @data['playerData']['permadeathMode'] = toggle ? 1 : 0
      :success
    end

    def toggle_fly_mode
      toggle = @data['playerData']['infiniteAirJump'] == false
      Rbcli.log.info "Toggling fly mode #{toggle ? 'ON' : 'OFF'}", 'CHEATS'
      @data['playerData']['infiniteAirJump'] = toggle ? true : false
      :success
    end
  end
end