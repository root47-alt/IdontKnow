--!strict
-- Golden [VIP] tag in chat for VIP pass owners (TextChatService), and the
-- rebirth count.
--
-- A bonus while Roblox allows it, not something the pass promises: Roblox's
-- updated chat (every game is moved to it in February 2027, and it is the
-- only chat from May 2027) no longer lets games read or change messages, so
-- OnIncomingMessage and PrefixText stop working. The place opts out for now
-- (TextChatService.PlatformIntegratedChat = Disabled in default.project.json).
-- Roblox plans "role badges" for chat as the replacement: use those for VIP
-- once they exist. Nothing here may break chat when the tag stops working.

local Players = game:GetService("Players")
local TextChatService = game:GetService("TextChatService")

local Chat = {}

function Chat.Start()
	local function tag(message: TextChatMessage): TextChatMessageProperties?
		local source = message.TextSource
		if not source then
			return nil
		end
		local speaker = Players:GetPlayerByUserId(source.UserId)
		if not speaker then
			return nil
		end
		local properties = Instance.new("TextChatMessageProperties")
		local prefix = message.PrefixText
		if speaker:GetAttribute("VIP") == true then
			prefix = "<font color='#FFD84A'>[VIP]</font> " .. prefix
		end
		local rebirths = speaker:GetAttribute("Rebirths")
		if type(rebirths) == "number" and rebirths > 0 then
			prefix = "<font color='#B98CFF'>[♻️" .. tostring(rebirths) .. "]</font> " .. prefix
		end
		if prefix == message.PrefixText then
			return nil
		end
		properties.PrefixText = prefix
		return properties
	end
	-- (pcall: once the callback is no longer supported, setting it may fail.)
	pcall(function()
		TextChatService.OnIncomingMessage = function(message: TextChatMessage): TextChatMessageProperties?
			local ok, properties = pcall(tag, message)
			return if ok then properties else nil
		end
	end)
end

return Chat
