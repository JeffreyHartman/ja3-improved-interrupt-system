-- Uploads the loaded build of the mod and its Workshop screenshots to Steam. tools/workshop-upload.sh runs it in the debug build.
-- Steam_Upload deletes each screenshot of an earlier upload that this upload does not send.
local mod = Mods["ImprovedInterruptSystem"]
local function text(v)
	local ok, s = pcall(_InternalTranslate, v)
	return ok and tostring(s) or tostring(v)
end
for i = 1, 5 do
	local file = string.format("AppData/WorkshopShots/shot-%d.jpg", i)
	mod["screenshot" .. i] = io.exists(file) and file or ""
end
if iis_change_note then
	mod.last_changes = iis_change_note
end
iis_upload = { done = false, messages = {} }
local socket = {
	ShowMessage = function(self, title, message)
		table.insert(iis_upload.messages, text(title) .. ": " .. text(message))
	end,
	WaitQuestion = function()
		return "ok"
	end,
}
CreateRealTimeThread(function()
	UploadMod(socket, mod, {}, Steam_PrepareForUpload, Steam_Upload)
	Sleep(500)
	while IsValidThread(ModUploadThread) do Sleep(500) end
	iis_upload.done = true
end)
return "started v" .. tostring(mod.version)
