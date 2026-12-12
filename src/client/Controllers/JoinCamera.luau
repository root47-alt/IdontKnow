--!strict
--[[
	Turns the camera into the player's factory when they arrive there.

	A new character appears on a spawn pad in the hub, and the server moves it
	to the player's plot a moment later. If Roblox's camera has seen it by then,
	it keeps looking the way that pad faced. On plot 1, which the first player of
	every server gets, that is straight out of the gate, with the factory and the
	first button behind them. (In Studio: about half of all joins and respawns.)
]]

local Players = game:GetService("Players")
local Workspace = game:GetService("Workspace")

local player = Players.LocalPlayer

local JoinCamera = {}

-- Behind the player, looking down on them a little: how Roblox's camera starts.
local DISTANCE = 12.5
local LOOK_DOWN = math.rad(15)
local FOCUS = Vector3.new(0, 1.5, 0) -- above the middle of the character
local ARRIVED = 12 -- studs from the plot's spawn point
local GIVE_UP = 10 -- seconds

-- Where the server puts the player's character on their plot.
local function spawnPoint(): BasePart?
	local id = player:GetAttribute("PlotId")
	local plots = Workspace:FindFirstChild("Plots")
	local plot = plots and type(id) == "number" and plots:FindFirstChild("Plot" .. tostring(id))
	local point = plot and plot:FindFirstChild("Spawn")
	return if point and point:IsA("BasePart") then point else nil
end

-- Turns Roblox's camera to look the way `point` faces. Only setting CFrame would
-- do on a computer. On a touch screen the camera follows the player: it goes by
-- where it was itself a frame ago, and would turn right back. Its "Track" type
-- doesn't, so it is that for the one frame in which it takes the new direction.
local function turn(camera: Camera, root: BasePart, point: BasePart)
	-- Start where in a frame task.wait() always returns. From an event, the wait
	-- below could end in that same frame, before the camera has been updated.
	task.wait()
	local focus = root.CFrame.Position + FOCUS
	local look = (point.CFrame * CFrame.Angles(-LOOK_DOWN, 0, 0)).LookVector
	camera.CameraType = Enum.CameraType.Track
	camera.CFrame = CFrame.lookAt(focus - look * DISTANCE, focus)
	task.wait()
	camera.CameraType = Enum.CameraType.Custom
end

-- Waits until the character is on the plot, then turns the camera once. From
-- there on it is the player's.
local function turnOnArrival(character: Model)
	local root = character:WaitForChild("HumanoidRootPart", GIVE_UP)
	if not root or not root:IsA("BasePart") then
		return
	end
	local deadline = os.clock() + GIVE_UP
	-- (CharacterAdded can come a moment before the character is in the Workspace.)
	while not character.Parent and os.clock() < deadline do
		task.wait()
	end
	while character.Parent and os.clock() < deadline do
		local point = spawnPoint()
		local camera = Workspace.CurrentCamera
		if point and camera and (root.CFrame.Position - point.CFrame.Position).Magnitude < ARRIVED then
			turn(camera, root, point)
			return
		end
		task.wait()
	end
end

function JoinCamera.Start()
	player.CharacterAdded:Connect(turnOnArrival)
	-- (Somebody who had to wait for a free plot is moved there later.)
	player:GetAttributeChangedSignal("PlotId"):Connect(function()
		local character = player.Character
		if character then
			turnOnArrival(character)
		end
	end)
	local character = player.Character
	if character then
		task.spawn(turnOnArrival, character)
	end
end

return JoinCamera
