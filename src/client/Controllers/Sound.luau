--!strict
-- Plays UI / gameplay sounds and the optional background music.

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local SoundService = game:GetService("SoundService")

local Config = require(ReplicatedStorage:WaitForChild("Shared"):WaitForChild("Config"))

local player = Players.LocalPlayer

local Sound = {}

local sounds: { [string]: Sound } = {}
local baseSpeed: { [string]: number } = {}
local music: Sound? = nil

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
	s.PlaybackSpeed = (baseSpeed[name] or 1) * (pitch or 1)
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
	for name, info in Config.Sounds do
		if info.Id ~= "" then
			local s = Instance.new("Sound")
			s.Name = name
			s.SoundId = info.Id
			s.Volume = info.Volume
			s.Parent = folder
			sounds[name] = s
			baseSpeed[name] = info.Speed
		end
	end
	if Config.Music ~= "" then
		local m = Instance.new("Sound")
		m.Name = "Music"
		m.SoundId = Config.Music
		m.Looped = true
		m.Volume = 0.25
		m.Parent = folder
		music = m
	end
	player:GetAttributeChangedSignal("Setting_Music"):Connect(updateMusic)
	updateMusic()
end

return Sound
