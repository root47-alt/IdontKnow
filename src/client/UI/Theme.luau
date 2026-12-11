--!strict
-- Colours, fonts and sizes shared by all client UI.

local Theme = {}

Theme.Font = Enum.Font.FredokaOne

Theme.Colors = {
	Green = Color3.fromRGB(92, 220, 90),
	GreenDark = Color3.fromRGB(46, 160, 70),
	Purple = Color3.fromRGB(138, 92, 255),
	PurpleDark = Color3.fromRGB(92, 56, 200),
	Gold = Color3.fromRGB(255, 200, 50),
	GoldDark = Color3.fromRGB(220, 150, 20),
	Blue = Color3.fromRGB(70, 170, 255),
	BlueDark = Color3.fromRGB(40, 110, 220),
	Pink = Color3.fromRGB(255, 105, 180),
	PinkDark = Color3.fromRGB(210, 60, 140),
	Teal = Color3.fromRGB(40, 200, 185),
	TealDark = Color3.fromRGB(20, 140, 130),
	Red = Color3.fromRGB(255, 80, 90),
	RedDark = Color3.fromRGB(200, 40, 60),
	Gray = Color3.fromRGB(150, 155, 175),
	GrayDark = Color3.fromRGB(100, 104, 125),
	Outline = Color3.fromRGB(30, 24, 54),
	Panel = Color3.fromRGB(250, 248, 255),
	PanelAlt = Color3.fromRGB(236, 232, 252),
	Text = Color3.fromRGB(255, 255, 255),
	TextDark = Color3.fromRGB(46, 40, 76),
	Money = Color3.fromRGB(130, 255, 140),
}

Theme.ReferenceSize = Vector2.new(1280, 720)

return Theme
