--------------------------------------------------------------------------------
-- File:         lexiftool/Vivo.lua
-- Ported from:  lib/Image/ExifTool/Vivo.pm
--
-- Description:  Read the Vivo UUID box in MP4 videos
--
-- Notes:      - sample from https://sourceforge.net/p/exiftool/discussion/dev/thread/3b1a2d35ad/
--
-- Revisions:    2026-12-03 - P. Harvey Created
--
-- Port notes:   complete: the Main table, processed by JSON.ProcessJSON as
--               upstream.  Wired where upstream wires it: the 'UUID-Vivo'
--               entry of the 'uuid' atom in QuickTime.Main (WriteLast).
--------------------------------------------------------------------------------

local JSON = require('lexiftool.JSON')  -- (upstream `use Image::ExifTool::JSON`)

local Vivo = {}

Vivo.Main = {
    GROUPS = { [0] = 'JSON', [1] = 'JSON', [2] = 'Camera' },
    VARS = { NO_LOOKUP = 1, LONG_TAGS = 1 },
    PROCESS_PROC = JSON.ProcessJSON,
    NOTES = "Tags seen in vivoMediaExtInfo UUID box of Android live photo MP4's.",
    ['com.android.camera.takenmodel']   = 'TakenModel',
    ['com.android.camera.camerafacing'] = 'CameraFacing',
    ['com.android.camera.imageTime']    = 'ImageTime',
    ['com.android.camera.moduleid']     = 'ModuleID',
    ['com.android.camera.livephoto']    = 'LivePhoto',
    ['version']                         = 'VivoVersion',
    ['com.android.camera.faceInfo']     = 'FaceInfo',
}

return Vivo
