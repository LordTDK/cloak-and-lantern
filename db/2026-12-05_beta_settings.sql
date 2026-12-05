-- Beta settings (applied directly):
update app_settings set value = 'false'::jsonb where key = 'test_tools';   -- test tools off (set 'true' to switch back on)
-- start_game now needs at least 6 players (bots count).
