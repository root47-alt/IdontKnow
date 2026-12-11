--!strict
-- Plays UI / gameplay sounds and the optional background music.

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local SoundService = game:GetService("SoundService")

local Config = require(ReplicatedStorage:WaitForChild("Shared"):WaitForChild("Config"))

local player = Players.LocalPlayer

local Sound = {}

local sounds: { [string]: Sound } = {}
local music: Sound? = nil

local VOLUMES = {
	Purchase = 0.6,
	Collect = 0.5,
	Click = 0.4,
	Error = 0.4,
	Rebirth = 0.7,
	Reward = 0.6,
}

local function soundsOn(): boolean
	return player:GetAttribute("Setting_Sounds") ~= false
end

local function musicOn(): boolean
	return player:GetAttribute("Setting_Music") ~= false
end

function Sound.Play(name: string, pitch: number?)
	if not soundsOn() then
		return
	end
	local s = sounds[name]
	if not s then
		return
	end
	s.PlaybackSpeed = pitch or 1
	SoundService:PlayLocalSound(s)
end

local function updateMusic()
	if music then
		if musicOn() then
			if not music.IsPlaying then
				music:Play()
			end
		else
			music:Stop()
		end
	end
end

function Sound.Start()
	local folder = Instance.new("Folder")
	folder.Name = "GameSounds"
	folder.Parent = SoundService
	for name, id in Config.Sounds :: { [string]: string } do
		if name ~= "Music" and id ~= "" then
			local s = Instance.new("Sound")
			s.Name = name
			s.SoundId = id
			s.Volume = VOLUMES[name] or 0.5
			s.Parent = folder
			sounds[name] = s
		end
	end
	if Config.Sounds.Music ~= "" then
		local m = Instance.new("Sound")
		m.Name = "Music"
		m.SoundId = Config.Sounds.Music
		m.Looped = true
		m.Volume = 0.25
		m.Parent = folder
		music = m
	end
	player:GetAttributeChangedSignal("Setting_Music"):Connect(updateMusic)
	updateMusic()
end

return Sound
