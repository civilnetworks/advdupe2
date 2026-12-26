--Save a file to the client
local function SaveFile(ply, cmd, args)
	if(not ply.AdvDupe2 or not ply.AdvDupe2.Entities or next(ply.AdvDupe2.Entities)==nil)then AdvDupe2.Notify(ply,"Duplicator is empty, nothing to save.", NOTIFY_ERROR) return end
	if(not game.SinglePlayer() and CurTime()-(ply.AdvDupe2.FileMod or 0) < 0)then 
		AdvDupe2.Notify(ply,"Cannot save at the moment. Please Wait...", NOTIFY_ERROR)
		return
	end
	
	if(ply.AdvDupe2.Pasting || ply.AdvDupe2.Downloading)then
		AdvDupe2.Notify(ply,"Advanced Duplicator 2 is busy.",NOTIFY_ERROR)
		return false 
	end

	ply.AdvDupe2.FileMod = CurTime()+tonumber(GetConVarString("AdvDupe2_FileModificationDelay")+2)
	
	local name = string.Explode("/", args[1])
	ply.AdvDupe2.Name = name[#name]
	
	net.Start("AdvDupe2_SetDupeInfo")
		net.WriteString(ply.AdvDupe2.Name)
		net.WriteString(ply:Nick())
		net.WriteString(os.date("%d %B %Y"))
		net.WriteString(os.date("%I:%M %p"))
		net.WriteString("")
		net.WriteString(args[2] or "")
		net.WriteString(table.Count(ply.AdvDupe2.Entities))
		net.WriteString(#ply.AdvDupe2.Constraints)
	net.Send(ply)
	
	local Tab = {Entities = ply.AdvDupe2.Entities, Constraints = ply.AdvDupe2.Constraints, HeadEnt = ply.AdvDupe2.HeadEnt, Description=args[2]}

	AdvDupe2.Encode( Tab, AdvDupe2.GenerateDupeStamp(ply), function(data)
		AdvDupe2.SendToClient(ply, data, 0)
	end)
end
concommand.Add("AdvDupe2_SaveFile", SaveFile)

function AdvDupe2.SendToClient(ply, data, autosave)
	if(not IsValid(ply))then return end
	ply.AdvDupe2.Downloading = true
	AdvDupe2.InitProgressBar(ply,"Saving:")

	local playload = {
		autosave = autosave,
		dupe = data,
	}

	express.Send("AdvDupe2_ReceiveFile", playload, ply, function(ply)
		ply.AdvDupe2.Downloading = false
	end)
end

function AdvDupe2.LoadDupe(ply,success,dupe,info,moreinfo)
	if(not IsValid(ply))then return end
			
	if not success then 
		AdvDupe2.Notify(ply,"Could not open "..dupe,NOTIFY_ERROR)
		return
	end
			
	if(not game.SinglePlayer())then
		if(tonumber(GetConVarString("AdvDupe2_MaxConstraints"))~=0 and #dupe["Constraints"]>tonumber(GetConVarString("AdvDupe2_MaxConstraints")))then
			AdvDupe2.Notify(ply,"Amount of constraints is greater than "..GetConVarString("AdvDupe2_MaxConstraints"),NOTIFY_ERROR)
			return false
		end
	end

	ply.AdvDupe2.Entities = {}
	ply.AdvDupe2.Constraints = {}
	ply.AdvDupe2.HeadEnt={}
	ply.AdvDupe2.Revision = info.revision

	if(info.ad1)then

		ply.AdvDupe2.HeadEnt.Index = tonumber(moreinfo.Head)
		local spx,spy,spz = moreinfo.StartPos:match("^(.-),(.-),(.+)$")
		ply.AdvDupe2.HeadEnt.Pos = Vector(tonumber(spx) or 0, tonumber(spy) or 0, tonumber(spz) or 0)
		local z = (tonumber(moreinfo.HoldPos:match("^.-,.-,(.+)$")) or 0)*-1
		ply.AdvDupe2.HeadEnt.Z = z
		ply.AdvDupe2.HeadEnt.Pos.Z = ply.AdvDupe2.HeadEnt.Pos.Z + z
		local Pos
		local Ang
		for k,v in pairs(dupe["Entities"])do
			Pos = nil
			Ang = nil
			if(v.SavedParentIdx)then 
				if(not v.BuildDupeInfo)then v.BuildDupeInfo = {} end
				v.BuildDupeInfo.DupeParentID = v.SavedParentIdx
				Pos = v.LocalPos*1
				Ang = v.LocalAngle*1
			end
			for i,p in pairs(v.PhysicsObjects)do
				p.Pos = Pos or (p.LocalPos*1)
				p.Pos.Z = p.Pos.Z - z
				p.Angle = Ang or (p.LocalAngle*1)
				p.LocalPos = nil
				p.LocalAngle = nil
				p.Frozen = not p.Frozen -- adv dupe 2 does this wrong way 
			end
			v.LocalPos = nil
			v.LocalAngle = nil
		end

		ply.AdvDupe2.Entities = dupe["Entities"]
		ply.AdvDupe2.Constraints = dupe["Constraints"]
		
	else	
		ply.AdvDupe2.Entities = dupe["Entities"]
		ply.AdvDupe2.Constraints = dupe["Constraints"]
		ply.AdvDupe2.HeadEnt = dupe["HeadEnt"]
	end
	AdvDupe2.ResetOffsets(ply, true)
end

local UPLOAD_COOLDOWN = 2

-- Max upload size in bytes, from AdvDupe2_MaxFileSize (kilobytes)
local function MaxUploadBytes()
	return math.max(GetConVar("AdvDupe2_MaxFileSize"):GetFloat(), 0) * 1024
end

-- Same permission check the tool itself runs (CanTool for "advdupe2"), aimed at the world
local function PlayerCanUpload(ply)
	local pos = ply:GetPos()
	local tr = {
		Hit = true, HitWorld = true, HitNonWorld = false, Entity = game.GetWorld(),
		HitPos = pos, StartPos = pos, Normal = Vector(1, 0, 0), HitNormal = Vector(0, 0, 0), Fraction = 1,
	}

	return hook.Run("CanTool", ply, tr, "advdupe2") ~= false
end

-- Runs before the server downloads the upload: refuse it without fetching anything
express.ReceivePreDl("AdvDupe2_ReceiveFile", function(_, ply, _, size)
	if not IsValid(ply) then return false end
	if not ply.AdvDupe2 then ply.AdvDupe2 = {} end

	if (ply.AdvDupe2.NextUpload or 0) > CurTime() then return false end
	ply.AdvDupe2.NextUpload = CurTime() + UPLOAD_COOLDOWN

	if not PlayerCanUpload(ply) then return false end

	if type(size) ~= "number" or size > MaxUploadBytes() then
		AdvDupe2.Notify(ply, "Duplicator Upload Failed! File is too large.", NOTIFY_ERROR, 5)
		return false
	end
end)

express.Receive("AdvDupe2_ReceiveFile", function(ply, data)
	if not IsValid(ply) then return end
	if not ply.AdvDupe2 then ply.AdvDupe2 = {} end

	-- The pre-download check is skipped when the size lookup fails, so check again here
	if (ply.AdvDupe2.NextUploadDecode or 0) > CurTime() then return end
	ply.AdvDupe2.NextUploadDecode = CurTime() + UPLOAD_COOLDOWN

	if not PlayerCanUpload(ply) then return end
	if type(data) ~= "table" or type(data.dupe) ~= "string" then
		AdvDupe2.Notify(ply, "Duplicator Upload Failed!", NOTIFY_ERROR, 5)
		return
	end
	if #data.dupe > MaxUploadBytes() then
		AdvDupe2.Notify(ply, "Duplicator Upload Failed! File is too large.", NOTIFY_ERROR, 5)
		return
	end

	-- The decoders for these (Advanced Duplicator 1 and the first two AdvDupe2 formats) take minutes on a crafted file
	local revision = string.match(data.dupe, "^AD2F(.)")
	if not revision or string.byte(revision) < 3 then
		AdvDupe2.Notify(ply, "Duplicator Upload Failed! This dupe's format is too old.", NOTIFY_ERROR, 5)
		return
	end

	ply.AdvDupe2.Name = string.match(type(data.name) == "string" and data.name or "", "([%w_ ]+)") or "Advanced Duplication"

	local dupe = data.dupe

	if dupe then
		AdvDupe2.LoadDupe(ply, AdvDupe2.Decode(dupe))
	else
		AdvDupe2.Notify(ply, "Duplicator Upload Failed!", NOTIFY_ERROR, 5)
	end
end)