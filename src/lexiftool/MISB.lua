--------------------------------------------------------------------------------
-- File:         lexiftool/MISB.lua
-- Ported from:  lib/Image/ExifTool/MISB.pm
--
-- Description:  Read Motion Industry Standards Board metadata
--
-- Revisions:    2022/10/08 - P. Harvey Created
--               2026/12/02 - PH Update to ST0601.19 and support BER-OID tag ID's and IMAPB values
--               2026/12/04 - PH Added support for ST1107.4
--
-- References: 1) https://dokumen.tips/documents/nato-standardization-agreement-stanag-4609-ed-3.html
--             2) https://upload.wikimedia.org/wikipedia/commons/1/19/MISB_Standard_0601.pdf
--             3) https://dokumen.tips/documents/misb-st-010211-standard-security-metadata-universal-standard-describes-the-use.html
--             4) https://github.com/raytheonbbn/tak-video-restreamer/blob/main/shared/klv.py
--             5) https://docs.rs/misb/latest/src/misb/st0601.rs.html
--
-- Port notes:   complete: all eleven tables (Main, UASDatalink,
--               Geopositioning, Security, VMTI, SAR, RangeImage,
--               Georegistration, CompositeImaging, ChurchillNav, Unknown)
--               plus GetFloat16, ReadBEROID, ReadIMAPB, ProcessKLV and
--               ParseMISB.
--               ReadBEROID returns the updated offset as a second value
--               where Perl assigns it to the caller's argument ($_[1]).
--               The `%timeInfo`/`%latInfo`/`%lonInfo`/`%altInfo` hashes that
--               upstream spreads into single tag entries become the
--               `timeInfo()`/`latInfo()`/`lonInfo()`/`altInfo()` helpers
--               below, as Garmin.lua does for the same construct.
--               ReadIMAPB accumulates the raw integer through perl.uv, so a
--               value of 8 bytes stays exact where Perl's would too.
--               Wired where upstream wires it: the type 0x06/0x15 branch of
--               M2TS.ParsePID.
--               Upstream bugs not reproduced (doc/differences.md): the tags
--               of a Segment or Amend set get the family 1 group name their
--               SetGroup1 gives (ProcessKLV), and every tag spreading
--               `%timeInfo` the group of its own table, not that of the
--               first such tag asked for its groups (Perl shares one Groups
--               hash among them).
--------------------------------------------------------------------------------

local ExifTool = require('lexiftool')
-- (GPS is required at the point of use, not at the top: a top-level require
--  would load it for every file that loads this module, and
--  BuildCompositeTags derives its worklist from `package.loaded`)
local perl = require('lexiftool.perl')
local matches = perl.matches
local substr = perl.substr
local sprintf = perl.sprintf
local str = perl.str
local length = perl.length
local int, log, abs = perl.int, perl.log, math.abs
local at, uv = perl.at, perl.uv
local pack, unpack = perl.pack, perl.unpack
local isMatch = perl.isMatch
local perlTruthy = ExifTool.perlTruthy
local Get8u = ExifTool.Get8u
local Get16u = ExifTool.Get16u
local ReadValue = ExifTool.ReadValue

local MISB = {}

-- (in Perl every tag that spreads %timeInfo shares its one Groups hash, which
--  GetGroup fills in with the family 1 group of the first such tag it is asked
--  about, so all of them, in every table, take that table's group name; each
--  tag here gets a Groups table of its own and the group of its own table --
--  doc/differences.md)
local function timeInfo(t)
    t.Groups = { [2] = 'Time' }
    t.Format = 'int64u'
    t.ValueConv = function(_self, val) return ExifTool.ConvertUnixTime(val / 1e6, 0, 6) .. 'Z' end
    t.PrintConv = function(self, val) return self:ConvertDateTime(val) end
    return t
end
local function latInfo(t)
    t.Signed = 1
    t.Min = -90; t.Max = 90
    t.PrintConv = function(self, val) return require('lexiftool.GPS').ToDMS(self, val, 1, 'N') end
    return t
end
local function lonInfo(t)
    t.Signed = 1
    t.Min = -180; t.Max = 180
    t.PrintConv = function(self, val) return require('lexiftool.GPS').ToDMS(self, val, 1, 'E') end
    return t
end
local function altInfo(t)
    t.Format = 'int16u'
    t.Min = -900; t.Max = 19000
    t.PrintConv = function(_self, val) return sprintf('%.2f m', val) end
    return t
end

-- default int/signed/float formats based on size of value data
local defFormat = {
    [1] = 'int8u',
    [2] = 'int16u',
    [4] = 'int32u',
    [8] = 'int64u',
}
local defSigned = {
    [1] = 'int8s',
    [2] = 'int16s',
    [4] = 'int32s',
    [8] = 'int64s',
}
local defFloat = {
    [2] = 'float16',
    [4] = 'float',
    [8] = 'double',
}

-- ranges of standard MISB integers
local stdRng = {
    int8u  = { 0, 0xff },
    int16u = { 0, 0xffff },
    int32u = { 0, 0xffffffff },
    int8s  = { -127, 127 },
    int16s = { -32767, 32767 },
    int32s = { -2147483647, 2147483647 },
}

MISB.Main = {
    GROUPS = { [0] = 'MISB', [1] = 'MISB', [2] = 'Other' },
    VARS = { LONG_TAGS = 5, NO_LOOKUP = 1 },
    NOTES = [[
        These tags are extracted from STANAG-4609 MISB (Motion Industry Standards
        Board) KLV-format metadata in M2TS videos.
    ]],
    ['060e2b34020b01010e01030101000000'] = {
        Name = 'UASDatalink',
        SubDirectory = { TagTable = 'lexiftool.MISB.UASDatalink' },
    },
    ['060e2b34020b01010e01030322000000'] = {
        Name = 'Geopositioning',
        SubDirectory = { TagTable = 'lexiftool.MISB.Geopositioning' },
    },
    ['060e2b34030101010e01030302000000'] = {
        Name = 'Security',
        SubDirectory = { TagTable = 'lexiftool.MISB.Security' },
    },
    ['060e2b34020b01010e01030306000000'] = {
        Name = 'VMTI',
        SubDirectory = { TagTable = 'lexiftool.MISB.VMTI' },
    },
    ['060e2b34020b01010e0103030d000000'] = {
        Name = 'SAR',
        SubDirectory = { TagTable = 'lexiftool.MISB.SAR' },
    },
    ['060e2b34020b01010e0103030c000000'] = {
        Name = 'RangeImage',
        SubDirectory = { TagTable = 'lexiftool.MISB.RangeImage' },
    },
    ['060e2b34020b01010e01030301000000'] = {
        Name = 'Georegistration',
        SubDirectory = { TagTable = 'lexiftool.MISB.Georegistration' },
    },
    ['060e2b34020b01010e01030302000000'] = {
        Name = 'CompositeImaging',
        SubDirectory = { TagTable = 'lexiftool.MISB.CompositeImaging' },
    },
    ['060e2b3402030101434e415644494147'] = { -- "CNAVDIAG" written by ChurchillNavigation ION
        Name = 'ChurchillNav',
        SubDirectory = {
            TagTable = 'lexiftool.MISB.ChurchillNav',
            ByteOrder = 'LittleEndian', -- !!
        },
    },
    ['<other>'] = {
        Name = 'Unknown',
        SubDirectory = { TagTable = 'lexiftool.MISB.Unknown' },
    },
}

-- UAS datalink local set tags (ref 2, MISB ST 0601.11)
MISB.UASDatalink = {
    GROUPS = { [0] = 'MISB', [1] = 'UASDatalink', [2] = 'Location' },
    PROCESS_PROC = false, -- predeclaration, see below for implementation
    VARS = { ID_FMT = 'dec', NO_LOOKUP = 1 },
    NOTES = [[
        Tags extracted from the MISB ST 0601.19 UAS Datalink local set.  These tags
        have a family 1 group name of "UASDatalink", unless they appear in a Segment
        or Amend set in which case their group name will be "Segment" or "Amend".
    ]],
--
-- Note: Tags without a Format default to unsigned integer of the stored length,
--       or signed if the "Signed" flag is set
--
    [1]  = 'Checksum',
    [2]  = timeInfo { Name = 'GPSDateTime' },
    [3]  = { Name = 'MissionID',                Format = 'string' },
    [4]  = { Name = 'TailNumber',               Format = 'string' },
    [5]  = { Name = 'GPSTrack',                 Min = 0, Max = 360 },
    [6]  = { Name = 'PitchAngle',               Signed = 1, Min = -20, Max = 20 },
    [7]  = { Name = 'RollAngle',                Signed = 1, Min = -50, Max = 50 },
    [8]  = { Name = 'TrueAirspeed',             PrintConv = function(_self, val) return str(val) .. ' m/s' end },
    [9]  = { Name = 'IndicatedAirspeed',        PrintConv = function(_self, val) return str(val) .. ' m/s' end },
    [10] = { Name = 'ProjectIDCode',            Format = 'string' },
    [11] = { Name = 'SensorName',               Format = 'string' },
    [12] = { Name = 'ImageCoordinateSystem',    Format = 'string' },
    [13] = latInfo { Name = 'GPSLatitude' },
    [14] = lonInfo { Name = 'GPSLongitude' },
    [15] = altInfo { Name = 'GPSAltitude' },
    [16] = { Name = 'HorizontalFieldOfView',    Min = 0, Max = 180 },
    [17] = { Name = 'VerticalFieldOfView',      Min = 0, Max = 180 },
    [18] = { Name = 'SensorRelativeAzimuthAngle',Min= 0, Max = 360 },
    [19] = { Name = 'SensorRelativeElevationAngle',Signed = 1, Min = -180, Max = 180 },
    [20] = { Name = 'SensorRelativeRollAngle',  Min = 0, Max = 360 },
    [21] = { Name = 'SlantRange',               Min = 0, Max = 5000000 },
    [22] = { Name = 'TargetWidth',              Min = 0, Max = 10000 },
    [23] = latInfo { Name = 'FrameCenterLatitude' },
    [24] = lonInfo { Name = 'FrameCenterLongitude' },
    [25] = altInfo { Name = 'FrameCenterElevation' },
    [26] = { Name = 'OffsetCornerLatitude1',    Signed = 1, Min = -0.075, Max = 0.075 },
    [27] = { Name = 'OffsetCornerLongitude1',   Signed = 1, Min = -0.075, Max = 0.075 },
    [28] = { Name = 'OffsetCornerLatitude2',    Signed = 1, Min = -0.075, Max = 0.075 },
    [29] = { Name = 'OffsetCornerLongitude2',   Signed = 1, Min = -0.075, Max = 0.075 },
    [30] = { Name = 'OffsetCornerLatitude3',    Signed = 1, Min = -0.075, Max = 0.075 },
    [31] = { Name = 'OffsetCornerLongitude3',   Signed = 1, Min = -0.075, Max = 0.075 },
    [32] = { Name = 'OffsetCornerLatitude4',    Signed = 1, Min = -0.075, Max = 0.075 },
    [33] = { Name = 'OffsetCornerLongitude4',   Signed = 1, Min = -0.075, Max = 0.075 },
    [34] = { Name = 'IcingDetected',            PrintConv = { [0] = 'n/a', [1] = 'No', [2] = 'Yes' } },
    [35] = { Name = 'WindDirection',            Min = 0, Max = 360 },
    [36] = { Name = 'WindSpeed',                Min = 0, Max = 100,  PrintConv = function(_self, val) return str(val) .. ' m/s' end },
    [37] = { Name = 'StaticPressure',           Min = 0, Max = 5000, PrintConv = function(_self, val) return str(val) .. ' mbar' end },
    [38] = { Name = 'DensityAltitude',          Min = -900, Max = 19000 },
    [39] = { Name = 'AirTemperature',           Signed = 1, PrintConv = function(_self, val) return str(val) .. ' C' end },
    [40] = latInfo { Name = 'TargetLocationLatitude' },
    [41] = lonInfo { Name = 'TargetLocationLongitude' },
    [42] = altInfo { Name = 'TargetLocationElevation' },
    [43] = { Name = 'TargetTrackGateWidth',     Min = 0, Max = 510 },
    [44] = { Name = 'TargetTrackGateHeight',    Min = 0, Max = 510 },
    [45] = { Name = 'TargetErrorEstimateCE90',  Min = 0, Max = 4095 },
    [46] = { Name = 'TargetErrorEstimateLE90',  Min = 0, Max = 4095 },
    [47] = { Name = 'GenericFlagData01',
        PrintConv = { BITMASK = {
            [0] = 'Laser range',
            [1] = 'Auto-track',
            [2] = 'IR polarity black',
            [3] = 'Icing detected',
            [4] = 'Slant range measured',
            [5] = 'Image invalid',
        }},
    },
    [48] = { Name = 'SecurityLocalMetadataSet', SubDirectory = { TagTable = 'lexiftool.MISB.Security' } },
    [49] = { Name = 'DifferentialPressure',     Min = 0, Max = 5000, PrintConv = function(_self, val) return str(val) .. ' mbar' end },
    [50] = { Name = 'AngleOfAttack',            Signed = 1, Min = -20, Max = 20 },
    [51] = { Name = 'VerticalSpeed',            Signed = 1, Min = -180, Max = 180, PrintConv = function(_self, val) return str(val) .. ' m/s' end },
    [52] = { Name = 'SideslipAngle',            Signed = 1, Min = -20, Max = 20 },
    [53] = { Name = 'AirfieldBarometricPressure',Format= 'int16u', Min = 0, Max = 5000 },
    [54] = altInfo { Name = 'AirfieldElevation' },
    [55] = { Name = 'RelativeHumidity',         Min = 0, Max = 100, PrintConv = function(_self, val) return str(val) .. ' %' end },
    [56] = { Name = 'GPSSpeed',                 PrintConv = function(_self, val) return str(val) .. ' m/s' end },
    [57] = { Name = 'GroundRange',              Min = 0, Max = 5000000 },
    [58] = { Name = 'FuelRemaining',            Min = 0, Max = 10000, PrintConv = function(_self, val) return str(val) .. ' kg' end },
    [59] = { Name = 'CallSign',                 Format = 'string' },
    [60] = { Name = 'WeaponLoad',               PrintConv = function(_self, val) return sprintf('0x%.4x', val) end },
    [61] = { Name = 'WeaponFired',              PrintConv = function(_self, val) return sprintf('0x%.2x', val) end },
    [62] = 'LaserPRFCode',
    [63] = { Name = 'SensorFieldOfViewName',
        PrintConv = {
            [0] = 'Ultranarrow',
            [1] = 'Narrow',
            [2] = 'Medium',
            [3] = 'Wide',
            [4] = 'Ultrawide',
            [5] = 'Narrow Medium',
            [6] = '2x Ultranarrow',
            [7] = '4x Ultranarrow',
        },
    },
    [64] = { Name = 'MagneticHeading',          Min = 0, Max = 360 },
    [65] = 'UAS_LSVersionNumber',
    [66] = { Name = 'TargetLocationCovarianceMatrix', Format = 'undef', Binary = 1 },
    [67] = latInfo { Name = 'AlternateLatitude' },
    [68] = lonInfo { Name = 'AlternateLongitude' },
    [69] = altInfo { Name = 'AlternateAltitude' },
    [70] = { Name = 'AlternateName',            Format = 'string' },
    [71] = { Name = 'AlternateHeading',         Min = 0, Max = 360 },
    [72] = timeInfo { Name = 'EventStartTime' },
    [73] = { Name = 'RVTLocalSet',              SubDirectory = { TagTable = 'lexiftool.MISB.Unknown' } }, -- ST0806 (can't find doc)
    [74] = { Name = 'VMTIDataSet',              SubDirectory = { TagTable = 'lexiftool.MISB.VMTI' } },
    [75] = altInfo { Name = 'SensorEllipsoidHeight' },
    [76] = altInfo { Name = 'AlternateEllipsoidHeight' },
    [77] = { Name = 'OperationalMode',
        PrintConv = {
            [0] = 'Other',
            [1] = 'Operational',
            [2] = 'Training',
            [3] = 'Exercise',
            [4] = 'Maintenance',
        },
    },
    [78] = altInfo { Name = 'FrameCenterHeightAboveEllipsoid' },
    [79] = { Name = 'SensorVelocityNorth',      Signed = 1, Min = -327, Max = 327, PrintConv = function(_self, val) return str(val) .. ' m/s' end },
    [80] = { Name = 'SensorVelocityEast',       Signed = 1, Min = -327, Max = 327, PrintConv = function(_self, val) return str(val) .. ' m/s' end },
    [81] = { Name = 'ImageHorizonPixelPack',    Format = 'undef',  Binary = 1 },
    [82] = latInfo { Name = 'CornerLatitude1' },
    [83] = lonInfo { Name = 'CornerLongitude1' },
    [84] = latInfo { Name = 'CornerLatitude2' },
    [85] = lonInfo { Name = 'CornerLongitude2' },
    [86] = latInfo { Name = 'CornerLatitude3' },
    [87] = lonInfo { Name = 'CornerLongitude3' },
    [88] = latInfo { Name = 'CornerLatitude4' },
    [89] = lonInfo { Name = 'CornerLongitude4' },
    [90] = { Name = 'FullPitchAngle',           Signed = 1, Min = -90, Max = 90 },
    [91] = { Name = 'FullRollAngle',            Signed = 1, Min = -90, Max = 90 },
    [92] = { Name = 'FullAngleOfAttack',        Signed = 1, Min = -90, Max = 90 },
    [93] = { Name = 'FullSideslipAngle',        Signed = 1, Min = -180, Max = 180 },
    [94] = { Name = 'MIISCoreIdentifier',       Format = 'undef',  Binary = 1 },
    [95] = { Name = 'SARMotionImageryData',     SubDirectory = { TagTable = 'lexiftool.MISB.SAR' } },
    [96] = { Name = 'TargetWidthExtended',      Format = 'IMAPB', Min = 0, Max = 1500000 },
    [97] = { Name = 'RangeImageLocalSet',       SubDirectory = { TagTable = 'lexiftool.MISB.RangeImage' } },
    [98] = { Name = 'GeoregistrationLocalSet',  SubDirectory = { TagTable = 'lexiftool.MISB.Georegistration' } },
    [99] = { Name = 'CompositeImagingLocalSet', SubDirectory = { TagTable = 'lexiftool.MISB.CompositeImaging' } },
    [100] = { Name = 'SegmentLocalSet',         SubDirectory = { TagTable = 'lexiftool.MISB.UASDatalink' }, SetGroup1 = 'Segment' },
    [101] = { Name = 'AmendLocalSet',           SubDirectory = { TagTable = 'lexiftool.MISB.UASDatalink' }, SetGroup1 = 'Amend' },
    [102] = { Name = 'SDCC-FLP',                Format = 'undef', Binary = 1 },
    [103] = { Name = 'DensityAltitudeExt',      Format = 'IMAPB', Min = -900, Max = 40000 },
    [104] = { Name = 'SensorEllipsoidHeightExt',Format = 'IMAPB', Min = -900, Max = 40000 },
    [105] = { Name = 'AltEllipsoidHeightExt',   Format = 'IMAPB', Min = -900, Max = 40000 },
    [106] = { Name = 'StreamDesignator',        Format = 'string' },
    [107] = { Name = 'OperationalBase',         Format = 'string' },
    [108] = { Name = 'BroadcastSource',         Format = 'string' },
    [109] = { Name = 'RangeToRecoveryLocation', Format = 'IMAPB', Min = 0, Max = 21000, PrintConv = function(_self, val) return str(val) .. ' km' end },
    [110] = { Name = 'TimeAirborne',            PrintConv = function(_self, val) return str(val) .. ' s' end },
    [111] = { Name = 'PropulsionUnitSpeed',     PrintConv = function(_self, val) return str(val) .. ' rpm' end },
    [112] = { Name = 'PlatformCourseAngle',     Format = 'IMAPB', Min = 0, Max = 360 },
    [113] = { Name = 'AltitudeAGL',             Format = 'IMAPB', Min = -900, Max = 40000 },
    [114] = { Name = 'RadarAltimeter',          Format = 'IMAPB', Min = -900, Max = 40000 },
    [115] = { Name = 'ControlCommand',          Format = 'undef', Binary = 1 },
    [116] = { Name = 'CtrlCmdVerificationList', Format = 'undef', Binary = 1 },
    [117] = { Name = 'SensorAzimuthRate',       Format = 'IMAPB', Min = -1000, Max = 1000, PrintConv = function(_self, val) return str(val) .. ' deg/s' end },
    [118] = { Name = 'SensorElevationRate',     Format = 'IMAPB', Min = -1000, Max = 1000, PrintConv = function(_self, val) return str(val) .. ' deg/s' end },
    [119] = { Name = 'SensorRollRate',          Format = 'IMAPB', Min = -1000, Max = 1000, PrintConv = function(_self, val) return str(val) .. ' deg/s' end },
    [120] = { Name = 'OnboardMiStoragePercentFull',Format='IMAPB',Min = 0, Max = 100, PrintConv = function(_self, val) return str(val) .. ' %' end },
    [121] = { Name = 'ActiveWavelengthList',    Format = 'undef', Binary = 1 },
    [122] = { Name = 'CountryCodes',            Format = 'undef', Binary = 1 },
    [123] = 'NumberOfNavsatsInView',
    [124] = {
        Name = 'PositioningMethodSource',
        PrintConv = { BITMASK = {
            [0] = 'On-board Inertial',
            [1] = 'GPS',
            [2] = 'Galileo',
            [3] = 'QZSS',
            [4] = 'NAVIC',
            [5] = 'GLONASS',
            [6] = 'BeiDou-1',
            [7] = 'BeiDou-2',
        }},
    },
    [125] = {
        Name = 'PlatformStatus',
        PrintConv = {
            [0] = 'Active',
            [1] = 'Pre-flight',
            [2] = 'Pre-flight-taxiing',
            [3] = 'Run-up',
            [4] = 'Take-off',
            [5] = 'Ingress',
            [6] = 'Manual Operation',
            [7] = 'Automated-orbit',
            [8] = 'Transitioning',
            [9] = 'Egress',
            [10] = 'Landing',
            [11] = 'Landed-taxiing',
            [12] = 'Landed-parked',
        },
    },
    [126] = {
        Name = 'SensorControlMode',
        PrintConv = {
            [0] = 'Off',
            [1] = 'Home Position',
            [2] = 'Uncontrolled',
            [3] = 'Manual Control',
            [4] = 'Calibrating',
            [5] = 'Auto, Holding Position',
            [6] = 'Auto, Tracking',
        },
    },
    [127] = { Name = 'SensorFrameRatePack',     Format = 'undef', Binary = 1 },
    [128] = { Name = 'WavelengthsList',         Format = 'undef', Binary = 1 },
    [129] = { Name = 'TargetID',                Format = 'string' },
    [130] = { Name = 'AirbaseLocations',        Format = 'undef', Binary = 1 },
    [131] = timeInfo { Name = 'TakeOffTime' },
    [132] = { Name = 'TransmissionFrequency',   Format = 'IMAPB', Min = 1, Max = 99999, PrintConv = function(_self, val) return str(val) .. ' MHz' end },
    [133] = { Name = 'OnboardMiStorageCapacity',PrintConv = function(_self, val) return str(val) .. ' GB' end },
    [134] = { Name = 'ZoomPercentage',          Format = 'IMAPB', Min = 0, Max = 100, PrintConv = function(_self, val) return str(val) .. ' %' end },
    [135] = { Name = 'CommunicationsMethod',    Format = 'string' },
    [136] = { Name = 'LeapSeconds',             Signed = 1 },
    [137] = { Name = 'CorrectionOffset',        Signed = 1, PrintConv = function(_self, val) return str(val) .. ' us' end },
    [138] = { Name = 'PayloadList',             Format = 'undef', Binary = 1 },
    [139] = { Name = 'ActivePayloads',          Format = 'undef', Binary = 1 },
    [140] = { Name = 'Tag140',                  Format = 'undef', Binary = 1, Unknown = 1 },
    [141] = { Name = 'WaypointList',            Format = 'undef', Binary = 1 },
    [142] = { Name = 'ViewDomain',              Format = 'undef', Binary = 1 },
    [143] = { Name = 'MetadataSubstreamIDPack', Format = 'undef', Binary = 1 },
}

-- Metric Geopositioning local set tags (MISB ST1107.4)
MISB.Geopositioning = {
    GROUPS = { [0] = 'MISB', [1] = 'Geopos', [2] = 'Location' },
    PROCESS_PROC = false, -- predeclaration, see below for implementation
    VARS = { ID_FMT = 'dec', NO_LOOKUP = 1 },
    NOTES = [[
        Tags extracted from the MISB ST 1107.4 Metric Geopositioning local set.
        These tags have a family 1 group name of "Geopos".
    ]],
    [1]  = { Name = 'SensorECEFPositionX',  Format = 'IMAPB', Min = 0, Max = 650 },
    [2]  = { Name = 'SensorECEFPositionY',  Format = 'IMAPB', Min = 0, Max = 650 },
    [3]  = { Name = 'SensorECEFPositionZ',  Format = 'IMAPB', Min = 0, Max = 650 },
    [4]  = { Name = 'SensorECEFVelocityX',  Format = 'IMAPB', Min = 0, Max = 70 },
    [5]  = { Name = 'SensorECEFVelocityY',  Format = 'IMAPB', Min = 0, Max = 70 },
    [6]  = { Name = 'SensorECEFVelocityZ',  Format = 'IMAPB', Min = 0, Max = 70 },
    [7]  = { Name = 'SensorAbsAzimuth',     Format = 'IMAPB', Min = 0, Max = 0.2 },
    [8]  = { Name = 'SensorAbsPitch',       Format = 'IMAPB', Min = 0, Max = 0.2 },
    [9]  = { Name = 'SensorAbsRoll',        Format = 'IMAPB', Min = 0, Max = 0.2 },
    [10] = { Name = 'SensorAbsAzimuthRate', Format = 'IMAPB', Min = 0, Max = 1 },
    [11] = { Name = 'SensorAbsPitchRate',   Format = 'IMAPB', Min = 0, Max = 1 },
    [12] = { Name = 'SensorAbsRollRate',    Format = 'IMAPB', Min = 0, Max = 1 },
    [13] = { Name = 'BoresightOffsetDeltaX',Format = 'IMAPB', Min = 0, Max = 650 },
    [14] = { Name = 'BoresightOffsetDeltaY',Format = 'IMAPB', Min = 0, Max = 650 },
    [15] = { Name = 'BoresightOffsetDeltaZ',Format = 'IMAPB', Min = 0, Max = 650 },
    [16] = { Name = 'BoresightDeltaAngle1', Format = 'IMAPB', Min = 0, Max = 2 },
    [17] = { Name = 'BoresightDeltaAngle2', Format = 'IMAPB', Min = 0, Max = 2 },
    [18] = { Name = 'BoresightDeltaAngle3', Format = 'IMAPB', Min = 0, Max = 2 },
    [19] = { Name = 'FocalPlanePrincipalPointOffsetY', Format = 'IMAPB', Min = 0, Max = 1 },
    [20] = { Name = 'FocalPlanePrincipalPointOffsetX', Format = 'IMAPB', Min = 0, Max = 1 },
    [21] = { Name = 'SensorCalEffFocalLength',         Format = 'IMAPB', Min = 0, Max = 350 },
    [22] = { Name = 'RadialDistortConstantParam',      Format = 'float' },
    [23] = { Name = 'FirstRadialDistortParam',         Format = 'float' },
    [24] = { Name = 'SecondRadialDistortParam',        Format = 'float' },
    [25] = { Name = 'ThirdRadialDistortParam',         Format = 'float' },
    [26] = { Name = 'FirstTangentialDecenteringParam', Format = 'float' },
    [27] = { Name = 'SecondTangentialDecenteringParam',Format = 'float' },
    [28] = { Name = 'ThirdTangentialDecenteringParam', Format = 'float' },
    [29] = { Name = 'DifferentialScaleAffineParam',    Format = 'float' },
    [30] = { Name = 'SkewnessAffineParam',  Format = 'float' },
    [31] = { Name = 'SlantRange',           Format = 'IMAPB', Min = 0, Max = 650 },
    -- 32 StandardDeviationAndCorrelationCoefficient FLP
    [33] = { Name = 'GeneralizedTransformLS', SubDirectory = { TagTable = 'lexiftool.MISB.Unknown' } },
    [34] = 'ImageRows',
    [35] = 'ImageColumns',
    -- 36 PixelSizeX IMAPB?
    -- 37 PixelSizeY IMAPB?
    [38] = 'SlantRangePedigree',
    [39] = { Name = 'LineCoordinate',       Format = 'float' },
    [40] = { Name = 'SampleCoordinate',     Format = 'float' },
    [41] = { Name = 'LRFDivergence',        Format = 'float' },
    [42] = { Name = 'ValidRangeOfRadialDistort', Format = 'float' },
    [43] = timeInfo { Name = 'GeoposPrecisionTimeStamp' },
    [44] = { Name = 'DocumentVersion',      Format = 'BER-OID' },
    [45] = 'CRC-16-CCITT',
    [46] = { Name = 'LeapSeconds',          Signed = 1 },
    [47] = { Name = 'SensorCalEffFocalLenExt', Format = 'IMAPB', Min = 0, Max = 350 },
}

-- tags from MISB ST 0102.11 local set
MISB.Security = {
    GROUPS = { [0] = 'MISB', [1] = 'Security', [2] = 'Document' },
    PROCESS_PROC = false, -- predeclaration, see below for implementation
    VARS = { ID_FMT = 'dec', NO_LOOKUP = 1 },
    NOTES = [[
        Tags extracted from the MISB ST 0102.11 Security Metadata local set.  These
        tags have a family 1 group name of "Security".
    ]],
    [1]  = { Name = 'SecurityClassification', PrintConv = {
        [1] = 'Unclassified',
        [2] = 'Restricted',
        [3] = 'Confidential',
        [4] = 'Secret',
        [5] = 'Top Secret',
    }},
    [2]  = { Name = 'ClassifyingCountryCodeMethod', PrintConv = {
        [0x01] = 'ISO-3166 Two Letter',
        [0x02] = 'ISO-3166 Three Letter',
        [0x03] = 'FIPS 10-4 Two Letter',
        [0x04] = 'FIPS 10-4 Four Letter',
        [0x05] = 'ISO-3166 Numeric',
        [0x06] = '1059 Two Letter',
        [0x07] = '1059 Three Letter',
        [0x0a] = 'FIPS 10-4 Mixed',
        [0x0b] = 'ISO 3166 Mixed',
        [0x0c] = 'STANAG 1059 Mixed',
        [0x0d] = 'GENC Two Letter',
        [0x0e] = 'GENC Three Letter',
        [0x0f] = 'GENC Numeric',
        [0x10] = 'GENC Mixed',
    }},
    [3]  = { Name = 'ClassifyingCountry',   Format = 'string', PrintConv = function(_self, val) return perl.subst(val, '^//', '') end },
    [4]  = 'SecuritySCI-SHIInformation',
    [5]  = { Name = 'Caveats',              Format = 'string' },
    [6]  = { Name = 'ReleasingInstructions',Format = 'string' },
    [7]  = { Name = 'ClassifiedBy',         Format = 'string' },
    [8]  = { Name = 'DerivedFrom',          Format = 'string' },
    [9]  = { Name = 'ClassificationReason', Format = 'string' },
    [10] = {
        Name = 'DeclassificationDate',
        Format = 'string',
        Groups = { [2] = 'Time' },
        ValueConv = function(_self, val) return perl.subst(val, [[(\d{4})(\d{2})(\d{2})]], '$1:$2:$3') end,
    },
    [11] = 'ClassificationAndMarkingSystem',
    [12] = { Name = 'ObjectCountryCodingMethod', PrintConv = {
        [0x01] = 'ISO-3166 Two Letter',
        [0x02] = 'ISO-3166 Three Letter',
        [0x03] = 'ISO-3166 Numeric',
        [0x04] = 'FIPS 10-4 Two Letter',
        [0x05] = 'FIPS 10-4 Four Letter',
        [0x06] = '1059 Two Letter',
        [0x07] = '1059 Three Letter',
        [0x0d] = 'GENC Two Letter',
        [0x0e] = 'GENC Three Letter',
        [0x0f] = 'GENC Numeric',
        [0x40] = 'GENC AdminSub',
    }},
    [13] = { Name = 'ObjectCountryCodes', Format = 'string', PrintConv = function(_self, val) return perl.subst(val, '^//', '') end },
    [14] = { Name = 'ClassificationComments', Format = 'string' },
    [15] = 'UMID',
    [16] = 'StreamID',
    [17] = 'TransportStreamID',
    [21] = 'ItemDesignatorID',
    [22] = { Name = 'SecurityVersion', PrintConv = function(_self, val) return '0102.' .. str(val) end },
    [23] = {
        Name = 'ClassifyingCountryCodingMethodDate',
        Groups = { [2] = 'Time' },
        Format = 'string',
        ValueConv = function(_self, val) return (val:gsub('%-', ':')) end,
    },
    [24] = {
        Name = 'ObjectCountryCodingMethodDate',
        Groups = { [2] = 'Time' },
        Format = 'string',
        ValueConv = function(_self, val) return (val:gsub('%-', ':')) end,
    },
}

-- tags from MISB ST 0903.5 local set
MISB.VMTI = {
    GROUPS = { [0] = 'MISB', [1] = 'VMTI', [2] = 'Other' },
    PROCESS_PROC = false, -- predeclaration, see below for implementation
    VARS = { ID_FMT = 'dec', NO_LOOKUP = 1 },
    NOTES = [[
        Tags extracted from the MISB ST 0903.5 Video Moving Target Indicator local
        set.  These tags have a family 1 group name of "VMTI".
    ]],
    [1]  = 'Checksum',
    [2]  = timeInfo { Name = 'PrecisionTimeStamp' },
    [3]  = { Name = 'VMTISystemName',       Format = 'string' },
    [4] = 'VMTI_LSVersionNum',
    [5] = 'TotalNumTargetsDetected',
    [6] = 'NumTargetsReported',
    [7] = 'MotionImageryFrameNum',
    [8] = 'FrameWidth',
    [9] = 'FrameHeight',
    [10] = { Name = 'VMTISourceSensor',     Format = 'string' },
    [11] = { Name = 'VMTIHorizontalFov',    Format = 'IMAPB', Min = 0, Max = 180 },
    [12] = { Name = 'VMTIVerticalFov',      Format = 'IMAPB', Min = 0, Max = 180 },
    [13] = { Name = 'MIIS_ID',              Format = 'undef', Binary = 1 },
    [101] = { Name = 'VTargetSeries',       Format = 'undef', Binary = 1 },
    [102] = { Name = 'AlgorithmSeries',     Format = 'undef', Binary = 1 },
    [103] = { Name = 'OntologySeries',      Format = 'undef', Binary = 1 },
}

-- tags from MISB ST 1206.1 local set
MISB.SAR = {
    GROUPS = { [0] = 'MISB', [1] = 'SAR', [2] = 'Other' },
    PROCESS_PROC = false, -- predeclaration, see below for implementation
    VARS = { ID_FMT = 'dec', NO_LOOKUP = 1 },
    NOTES = [[
        Tags extracted from the MISB ST 1206.1 Synthetic Aperture Radar Motion
        Imagery local set.  These tags have a family 1 group name of "SAR".
    ]],
    [1]  = { Name = 'GrazingAngle',                 Format = 'IMAPB', Min = 0, Max = 90 },
    [2]  = { Name = 'GroundPlaneSquintAngle',       Format = 'IMAPB', Min = -90, Max = 90 },
    [3]  = { Name = 'LookDirection',                PrintConv = { [0] = 'Left', [1] = 'Right' } },
    [4]  = { Name = 'ImagePlane',                   PrintConv = { [0] = 'Slant', [1] = 'Ground', [2] = 'Other' } },
    [5]  = { Name = 'RangeResolution',              Format = 'IMAPB', Min = 0, Max = 1e6 },
    [6]  = { Name = 'CrossRangeResolution',         Format = 'IMAPB', Min = 0, Max = 1e6 },
    [7]  = { Name = 'RangeImagePlanePixelSize',     Format = 'IMAPB', Min = 0, Max = 1e6 },
    [8]  = { Name = 'CrossRangeImagePlanePixelSize',Format = 'IMAPB', Min = 0, Max = 1e6 },
    [9]  = 'ImageRows',
    [10] = 'ImageColumns',
    [11] = { Name = 'RangeDirAngleTrueNorth',       Format = 'IMAPB', Min = 0, Max = 360 },
    [12] = { Name = 'TrueNorthDirRelTopImageEdge',  Format = 'IMAPB', Min = 0, Max = 360 },
    [13] = { Name = 'RangeLayoverAngleRelTrueNorth',Format = 'IMAPB', Min = 0, Max = 360 },
    [14] = { Name = 'GroundApertureAngularExtent',  Format = 'IMAPB', Min = 0, Max = 90 },
    [15] = { Name = 'ApertureDuration',             PrintConv = function(_self, val) return str(val) .. ' us' end },
    [16] = { Name = 'GroundTrackAngle',             Format = 'IMAPB', Min = 0, Max = 360 },
    [17] = { Name = 'MinimumDetectableVelocity',    Format = 'IMAPB', Min = 0, Max = 100 },
    [18] = { Name = 'TruePulseRepetitionFreq',      Format = 'IMAPB', Min = 0, Max = 1e6 },
    [19] = { Name = 'PulseRepetitionFreqScaleFactor',Format= 'IMAPB', Min = 0, Max = 1 },
    [20] = { Name = 'TransmitRFCenterFreq',         Format = 'IMAPB', Min = 0, Max = 1e12 },
    [21] = { Name = 'TransmitRFBandwidth',          Format = 'IMAPB', Min = 0, Max = 1e11 },
    [22] = { Name = 'RadarCrossSectionScaleFactor', Format = 'undef', Binary = 1 },
    [23] = timeInfo { Name = 'RefFramePrecisionTimeStamp' },
    [24] = { Name = 'RefFrameGrazingAngle',         Format = 'IMAPB', Min = 0, Max = 90 },
    [25] = { Name = 'RefFrameGroundPlaneSquintAngle',Format= 'IMAPB', Min = -90, Max = 90 },
    [26] = { Name = 'RefFrameRangeDirAngleRelTrueNorth',    Format = 'IMAPB', Min = 0, Max = 360 },
    [27] = { Name = 'RefFrameRangeLayoverAngleRelTrueNorth',Format = 'IMAPB', Min = 0, Max = 360 },
    [28] = 'DocumentVersion',
}

-- tags from MISB ST 1002.2 local set
MISB.RangeImage = {
    GROUPS = { [0] = 'MISB', [1] = 'RangeImage', [2] = 'Other' },
    PROCESS_PROC = false, -- predeclaration, see below for implementation
    VARS = { ID_FMT = 'dec', NO_LOOKUP = 1 },
    NOTES = [[
        Tags extracted from the MISB ST 1002.2 Range Motion Imagery local set.
        These tags have a family 1 group name of "RangeImage".
    ]],
    [1]  = timeInfo { Name = 'RangeImagePrecisionTimeStamp' },
    [11] = { Name = 'DocumentVersion',          Format = 'BER-OID' },
    [12] = { Name = 'RangeImageEnumerations',   Format = 'BER-OID' },
    [13] = { Name = 'SPRM',                     Format = 'float' },
    [14] = { Name = 'SPRMUncertainty',          Format = 'float' },
    [15] = { Name = 'SPRMRowCoordinate',        Format = 'float' },
    [16] = { Name = 'SPRMColumnCoordinate',     Format = 'float' },
    [17] = { Name = 'NumberofSectionsX',        Format = 'BER-OID' },
    [18] = { Name = 'NumberofSectionsY',        Format = 'BER-OID' },
    [19] = { Name = 'GeneralizedTransLocalSet', SubDirectory = { TagTable = 'lexiftool.MISB.Unknown' } },
    [20] = { Name = 'SectionDataVLP',           Format = 'undef', Binary = 1 },
    [21] = 'CRC-16-CCITT',
}

-- tags from MISB ST 1601.1 local set
MISB.Georegistration = {
    GROUPS = { [0] = 'MISB', [1] = 'Georeg', [2] = 'Other' },
    PROCESS_PROC = false, -- predeclaration, see below for implementation
    VARS = { ID_FMT = 'dec', NO_LOOKUP = 1 },
    NOTES = [[
        Tags extracted from the MISB ST 1601.1 Georegistration local set.  These
        tags have a family 1 group name of "Georeg".
    ]],
    [1] = 'DocumentVersion',
    [2] = { Name = 'AlgorithmName',             Format = 'string' },
    [3] = { Name = 'AlgorithmVersion',          Format = 'string' },
    [4] = { Name = 'CorrespondencePointsRowCol',Format = 'undef', Binary = 1 },
    [5] = { Name = 'CorrespondencePointsLatLon',Format = 'undef', Binary = 1 },
    [6] = { Name = 'SecondImageName',           Format = 'string' },
    [7] = { Name = 'AlgorithmConfigUUID',
        Format = 'undef',
        ValueConv = function(_self, val) return require('lexiftool.ASF').GetGUID(val) end,
    },
    [8] = { Name = 'CorrespondencePointsElevation',     Format = 'undef', Binary = 1 },
    [9] = { Name = 'CorrespondencePointsRowColStdDev',  Format = 'undef', Binary = 1 },
    [10]= { Name = 'CorrespondencePointsLatLonStdDev',  Format = 'undef', Binary = 1 },
}

-- tags from MISB ST 1602.1 local set
MISB.CompositeImaging = {
    GROUPS = { [0] = 'MISB', [1] = 'CompImage', [2] = 'Other' },
    PROCESS_PROC = false, -- predeclaration, see below for implementation
    VARS = { ID_FMT = 'dec', NO_LOOKUP = 1 },
    NOTES = [[
        Tags extracted from the MISB ST 1602.1 Composite Imaging local set.  These
        tags have a family 1 group name of "CompImage".
    ]],
    [1]  = timeInfo { Name = 'CompImagingPrecisionTimeStamp' },
    [2]  = { Name = 'DocumentVersion',         Format = 'BER-OID' },
    [3]  = 'SourceImageRows',
    [4]  = 'SourceImageColumns',
    [5]  = 'SourceImageAOIRows',
    [6]  = 'SourceImageAOIColumns',
    [7]  = { Name = 'SourceImageAOIPositionX', Signed = 1 },
    [8]  = { Name = 'SourceImageAOIPositionY', Signed = 1 },
    [9]  = 'Sub-ImageRows',
    [10] = 'Sub-ImageColumns',
    [11] = { Name = 'Sub-ImagePositionX',      Signed = 1 },
    [12] = { Name = 'Sub-ImagePositionY',      Signed = 1 },
    [13] = 'ActiveSub-ImageRows',
    [14] = 'ActiveSub-ImageColumns',
    [15] = { Name = 'ActiveSub-ImageOffsetX',  Signed = 1 },
    [16] = { Name = 'ActiveSub-ImageOffsetY',  Signed = 1 },
    [17] = 'Transparency',
    [18] = 'Z-Order',
}

-- I have seen these, but don't know what they are for - PH
-- (they look interesting, but remain static through my sample video)
MISB.ChurchillNav = {
    GROUPS = { [0] = 'MISB', [1] = 'Churchill', [2] = 'Other' },
    PROCESS_PROC = false, -- predeclaration, see below for implementation
    TAG_PREFIX = 'ChurchillNav',
    VARS = { ID_FMT = 'dec', NO_LOOKUP = 1 },
    NOTES = [[
        Proprietary tags used by Churchill Navigation units.  These tags are all
        currently unknown, but extracted with the Unknown option.  They have a
        family 1 group name of "Churchill".
    ]],
    -- Note: tag ID's are decimal (because the MISB specification uses decimal ID's)
    [1]  = { Name = 'ChurchillNav_0x0001', Format = 'double', Unknown = 1, Hidden = 1 },
    [2]  = { Name = 'ChurchillNav_0x0002', Format = 'double', Unknown = 1, Hidden = 1 },
    [3]  = { Name = 'ChurchillNav_0x0003', Format = 'double', Unknown = 1, Hidden = 1 },
    [4]  = { Name = 'ChurchillNav_0x0004', Format = 'double', Unknown = 1, Hidden = 1 },
    [5]  = { Name = 'ChurchillNav_0x0005', Format = 'double', Unknown = 1, Hidden = 1 },
    [6]  = { Name = 'ChurchillNav_0x0006', Format = 'double', Unknown = 1, Hidden = 1 },
    [9]  = { Name = 'ChurchillNav_0x0009', Format = 'double', Unknown = 1, Hidden = 1 },
    [10] = { Name = 'ChurchillNav_0x000a', Format = 'double', Unknown = 1, Hidden = 1 },
    [11] = { Name = 'ChurchillNav_0x000b', Format = 'string', Unknown = 1, Hidden = 1 },
    [12] = { Name = 'ChurchillNav_0x000c', Format = 'double', Unknown = 1, Hidden = 1 },
    [13] = { Name = 'ChurchillNav_0x000d', Format = 'double', Unknown = 1, Hidden = 1 },
    [14] = { Name = 'ChurchillNav_0x000e', Format = 'double', Unknown = 1, Hidden = 1 },
    [16] = { Name = 'ChurchillNav_0x0010', Format = 'double', Unknown = 1, Hidden = 1 },
    [17] = { Name = 'ChurchillNav_0x0011', Format = 'double', Unknown = 1, Hidden = 1 },
    [18] = { Name = 'ChurchillNav_0x0012', Format = 'double', Unknown = 1, Hidden = 1 },
    [20] = { Name = 'ChurchillNav_0x0014', Format = 'double', Unknown = 1, Hidden = 1 },
}

MISB.Unknown = {
    GROUPS = { [0] = 'MISB', [1] = 'MISB', [2] = 'Other' },
    PROCESS_PROC = false, -- predeclaration, see below for implementation
    NOTES = 'Other tags are extracted with the Unknown option.',
}


--------------------------------------------------------------------------------
-- Read a 16-bit IEEE floating-point value (untested)
-- Inputs: 0) data ref, 1) offset into data
-- Returns: floating-point value
function MISB.GetFloat16(dataPt, pos)
    local ival = Get16u(dataPt, pos)
    local sign = (ival & 0x8000) << 16
    local exp  = (ival & 0x7c00) >> 10
    local mant = (ival & 0x03ff)
    local float

    if exp == 0 then
        if mant == 0 then
            float = sign -- signed zero
        else
            -- normalize subnormal number
            exp = 127 - 14
            while (mant & 0x0400) == 0 do mant = mant << 1; exp = exp - 1 end
            mant = mant & 0x03ff
            float = sign | (exp << 23) | (mant << 13)
        end
    elseif exp == 0x1f then
        -- Inf or NaN (bias 255 in float)
        float = sign | 0x7f800000 | (mant << 13)
    else
        -- normalized: adjust bias from 15 to 127 (+112)
        float = sign | ((exp + 112) << 23) | (mant << 13)
    end
    return (unpack('f', pack('L', float)))
end

--------------------------------------------------------------------------------
-- Read a BER-OID value (untested)
-- Inputs: 0) data ref, 1) offset into data, 2) end offset, 3) update flag
-- Returns: integer value or undef on error
-- - updates input offset upon return if update flag is set
-- (Perl updates the caller's offset through its @_ alias, $_[1]; Lua returns
--  the offset as a second value instead: the updated one if the update flag
--  is set, else the one given)
function MISB.ReadBEROID(dataPt, pos, endPos, update)
    local pos0 = pos
    local val = Get8u(dataPt, pos) pos = pos + 1
    -- handle multi-byte values
    if (val & 0x80) ~= 0 then
        val = val & 0x7f
        while true do
            if (val & 0xfe000000) ~= 0 or pos >= endPos then return nil, pos0 end
            local more = Get8u(dataPt, pos) pos = pos + 1
            val = (val << 7) | (more & 0x7f)
            if (more & 0x80) == 0 then break end
        end
    end
    if perlTruthy(update) then pos0 = pos end
    return val, pos0
end

--------------------------------------------------------------------------------
-- Read an MISB IMAPB value
-- Inputs: 0) data ref, 1) position in data, 2) value length, 3/4) min/max scaling
-- Returns: decoded value or '<err>' on error
function MISB.ReadIMAPB(dataPt, pos, len, min, max)
    if len < 1 or len > 8 then return '<err>' end
    -- read high byte and check for ST1201 special values (>= 0xc8)
    local endPos = pos + len
    local raw = Get8u(dataPt, pos) pos = pos + 1
    if raw >= 0xc8 then
        if raw == 0xc8 then return '+inf' end
        if raw == 0xe8 then return '-inf' end
        if (raw & 0xf8) == 0xd0 then return 'NaN' end -- Quiet/Signaling NaN
        if (raw & 0xf8) == 0xf0 then return 'undef' end
        return '<reserved>'
    end
    -- add the remaining bytes of the unsigned integer
    while pos < endPos do raw = uv(raw * 256 + Get8u(dataPt, pos)) pos = pos + 1 end
    -- compute scaling factor: $scl = ceil(log2($max - $min))
    local dif = max - min
    local scl = int(log(dif) / log(2))
    if 2 ^ scl < dif then scl = scl + 1 end  -- account for possible round-off errors
    local rng = 2 ^ (scl - 8 * len + 1)
    -- map to floating-point value (and round off values near zero)
    local val = min + rng * raw
    if min < 0 and max > 0 and abs(val) < 0.5 * rng then val = 0 end
    return val
end

--------------------------------------------------------------------------------
-- Process KLV (Key-Length-Value) metadata
-- Inputs: 0) ExifTool ref, 1) dirInfo ref, 2) tag table ref
-- Returns: 1 if anything was extracted (and sets $$et{FoundKLV})
function MISB.ProcessKLV(et, dirInfo, tagTablePtr)
    local dataPt = dirInfo.DataPt
    local dirStart = dirInfo.DirStart
    local dirEnd = dirStart + dirInfo.DirLen
    local verbose = et.OPTIONS.Verbose
    local rtnVal = 0
    local pos

    et:VerboseDir(dirInfo.DirName, nil, dirInfo.DirLen)

    -- loop through KLV packets
    pos = dirStart
    while pos < dirEnd - 1 do
        local tag
        tag, pos = MISB.ReadBEROID(dataPt, pos, dirEnd, 1) -- (increments $pos)
        if tag == nil then break end
        local len = Get8u(dataPt, pos) pos = pos + 1
        if (len & 0x80) ~= 0 then
            local n = len & 0x7f
            if pos + n > dirEnd then break end
            len = 0
            for _ = 1, n do len = len * 256 + Get8u(dataPt, pos) pos = pos + 1 end
        end
        if pos + len > dirEnd then break end
        -- best guess at decoding the value
        local val, extra
        local tagInfo = tagTablePtr[tag] or { }
        local format = tagInfo.Format
        if not format then
            if perlTruthy(tagInfo.Signed) then format = defSigned[len] else format = defFormat[len] end
        elseif format == 'float' then
            format = defFloat[len]
        end
        if not format then
            -- treat as string or binary data
            val = substr(dataPt, pos, len)
            if not matches(val, [[^[\t\n\r\x20-\x7e]*$]]) then
                local dat = val
                val = { ref = 'SCALAR', value = dat }
            end
        elseif format == 'IMAPB' then
            val = MISB.ReadIMAPB(dataPt, pos, len, tagInfo.Min, tagInfo.Max)
        elseif format == 'BER-OID' then
            val = MISB.ReadBEROID(dataPt, pos, pos + len)
        elseif format == 'float16' then
            val = MISB.GetFloat16(dataPt, pos)
        else
            val = ReadValue(dataPt, pos, format, nil, len)
            if val == nil then pos = pos + len; goto next end
            if tagInfo.Min ~= nil and stdRng[format] and perlTruthy(length(val)) then
                -- scale according to min/max values
                local rng = stdRng[format]
                if val < at(rng, 0) then
                    val = 'n/a' -- (0x80, 0x8000 and 0x80000000 are error values)
                else
                    local min, max = tagInfo.Min, tagInfo.Max
                    val = min + (val - at(rng, 0)) / (at(rng, 1) - at(rng, 0)) * (max - min)
                end
            end
        end
        if perlTruthy(verbose) and tagInfo.Min ~= nil then
            extra = ', Min=' .. str(tagInfo.Min) .. ', Max=' .. str(tagInfo.Max)
        end
        -- (upstream takes SET_GROUP1 only from the Main-table entries in
        --  ParseMISB, which have no SetGroup1, so the tags of a Segment or Amend
        --  set keep the group name "UASDatalink" that its NOTES rule out; the
        --  port applies SetGroup1 here, for the set it names -- doc/differences.md)
        local oldGroup1 = et.SET_GROUP1
        if tagInfo.SetGroup1 then et.SET_GROUP1 = tagInfo.SetGroup1 end
        et:HandleTag(tagTablePtr, tag, val, {
            DataPt = dataPt,
            Start  = pos,
            Size   = len,
            Format = format,
            Extra  = extra,
        })
        et.SET_GROUP1 = oldGroup1
        rtnVal = 1; et.FoundKLV = 1
        pos = pos + len
        ::next::
    end
    return rtnVal
end

--------------------------------------------------------------------------------
-- Parse MISB metadata
-- Inputs: 0) ExifTool ref, 1) data ref, 2) tag table ref, 3) start offset
-- Returns: 1 if something was extracted, 0 otherwise
function MISB.ParseMISB(et, dataPt, tagTablePtr, start)
    local endPos = #dataPt
    local rtnVal = 0; et.FoundKLV = 0
    local unknown = et.OPTIONS.Unknown
    local verbose = et.OPTIONS.Verbose
    local pos

    -- increment document number in case we find any tags
    et.DOC_COUNT = (et.DOC_COUNT or 0) + 1
    et.DOC_NUM = et.DOC_COUNT
    et.INDENT = et.INDENT .. '| '

    if start == nil then start = 5 end
    -- $start allows us to skip the 5-byte Metadata Access Unit Cell header
    -- if necessary (ref 1 pg. 68).  Note that this header exists for stream
    -- type 0x15 "Synchronized Metadata", but not for type 0x06 "Private Data".
    --   0 - int8u: metadata service ID (0x00)
    --   1 - int8u: sequence number (increments each packet)
    --   2 - int8u: 0x0f (bits: cell fragmentation 00, decoder config 0, random access 0, reserved 1111)
    --   3-4 - int16u: data length (ie. packet length - 5)
    pos = start
    while pos + 16 < endPos do
        local key = unpack('H*', substr(dataPt, pos, 16))
        pos = pos + 16
        local len = Get8u(dataPt, pos)
        pos = pos + 1
        if (len & 0x80) ~= 0 then -- is this a BER long form integer? (Basic Encoding Rules)
            local n = len & 0x7f
            len = 0
            if pos + n > endPos then break end
            for _ = 1, n do len = len * 256 + Get8u(dataPt, pos) pos = pos + 1 end
        end
        local tagInfo = tagTablePtr[key]
        if tagInfo then
            -- (so Segment and Amend tags will carry these family 1 group names)
            et.SET_GROUP1 = tagInfo.SetGroup1
        else
            if perlTruthy(verbose) or perlTruthy(unknown) then
                tagInfo = { Name = 'MISB_' .. key }
                -- (byte 4 is 0x02 or 0x03 for a local set)
                if isMatch(substr(dataPt, pos+4, 1), "[\\x02\\x03]") then
                    tagInfo.SubDirectory = { TagTable = 'lexiftool.MISB.Unknown' }
                end
                et:VPrint(0, '  [adding ' .. tagInfo.Name .. ']\n')
                ExifTool.AddTagToTable(tagTablePtr, key, tagInfo)
            else
                -- skip this record
                pos = pos + len
                goto next
            end
        end
        if pos + len > endPos then
            et:VPrint(0, et.INDENT .. '(truncated record, ' .. str(len) .. ' bytes not available)\n')
            len = endPos - pos
        end
        et:HandleTag(tagTablePtr, key, nil, {
            DataPt  = dataPt,
            Start   = pos,
            Size    = len,
        })
        et.SET_GROUP1 = nil
        if perlTruthy(et.FoundKLV) or not tagInfo.SubDirectory then rtnVal = 1 end
        pos = pos + len
        ::next::
    end
    et.INDENT = substr(et.INDENT, 0, -2)
    et.DOC_NUM = nil
    if rtnVal == 0 then et.DOC_COUNT = et.DOC_COUNT - 1 end
    return rtnVal
end

MISB.UASDatalink.PROCESS_PROC = MISB.ProcessKLV
MISB.Geopositioning.PROCESS_PROC = MISB.ProcessKLV
MISB.Security.PROCESS_PROC = MISB.ProcessKLV
MISB.VMTI.PROCESS_PROC = MISB.ProcessKLV
MISB.SAR.PROCESS_PROC = MISB.ProcessKLV
MISB.RangeImage.PROCESS_PROC = MISB.ProcessKLV
MISB.Georegistration.PROCESS_PROC = MISB.ProcessKLV
MISB.CompositeImaging.PROCESS_PROC = MISB.ProcessKLV
MISB.ChurchillNav.PROCESS_PROC = MISB.ProcessKLV
MISB.Unknown.PROCESS_PROC = MISB.ProcessKLV

return MISB
