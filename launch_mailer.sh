cp ~/Project/git/alr/single_emailer/local.emailer.agent.plist ~/Library/LaunchAgents/local.emailer.plist && launchctl bootstrap gui/$(id -u) ~/Library/LaunchAgents/local.emailer.plist
