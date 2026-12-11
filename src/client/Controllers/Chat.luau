--!strict
-- Golden [VIP] tag in chat for VIP pass owners (TextChatService).

local Players = game:GetService("Players")
local TextChatService = game:GetService("TextChatService")

local Chat = {}

function Chat.Start()
	TextChatService.OnIncomingMessage = function(message: TextChatMessage): TextChatMessageProperties?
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
		properties.PrefixText = prefix
		return properties
	end
end

return Chat
