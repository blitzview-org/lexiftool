--------------------------------------------------------------------------------
-- File:         lexiftool.lua
-- Ported from:  lib/Image/ExifTool.pm
--
-- Description:  Read and write meta information
--
-- URL:          https://exiftool.org/
--
-- Revisions:    Nov. 12/2003 - P. Harvey Created
--               (See html/history.html for revision history)
--
-- Legal:        Copyright (c) 2003-2026, Phil Harvey (philharvey66 at gmail.com)
--               This library is free software; you can redistribute it and/or
--               modify it under the same terms as Perl itself.
--
-- Port notes:   read path subset; container/tag-table modules are loaded
--               lazily on first access, like upstream.  The two package
--               hashes of JPEG.pm that ExifTool.pm defines itself,
--               %Image::ExifTool::JPEG::yCbCrSubSampling and ::SOF, are
--               ExifTool.JPEG here (JPEG.lua carries them under its name), so
--               reading a JPEG loads no JPEG.lua; Charset.lua loads in Decode,
--               where upstream requires Charset.pm.
--               ProcessJPEG is ported in full, segment branch for segment
--               branch (incl. %markerLenBytes, the J2C markers, the
--               "Unknown ... segment" warning and the trailer/preview
--               scan) and the ImageDataHash of the image data.
--               %jpegMarker is published as ExifTool.jpegMarker, as
--               upstream's package hash, for Jpeg2000's %j2cMarker.
--               %readValueProc has every upstream format; Writer.pl's
--               Get64s/Get64u/GetFixed64s/GetExtended (Writer.lua) are
--               reached through AUTOLOAD stand-ins here, like the other
--               Writer.pl subs (SetNewValue, TimeNow, IsRawType, WriteInfo,
--               WriteJPEG, HexDump, VerboseInfo, ...): each stand-in calls
--               DoAutoLoad with the Perl name of the sub.  The tag tables'
--               `\&Image::ExifTool::WriteBinaryData`/CheckBinaryData/WriteTIFF
--               are these stand-ins, and so are the :DataAccess imports Write,
--               WriteValue and Tell (and Rationalize), so a read loads
--               Writer.lua only where upstream's AUTOLOAD loads Writer.pl.
--               The :DataAccess readers go through DoUnpackStd/DoUnpack/
--               DoUnpackDbl with %unpackStd and $swapBytes as upstream;
--               Get8s .. Get32u and Set16u/Set32u are C closures of
--               lexiftool.util over these upstream lines, which take every
--               call the C code does not (see Get8s); GetAddDirHash's,
--               TagTableKeys's and GroupMatches's loops, and SetFoundTags's
--               loop over the tag keys, run in C as well (util.addDirScan,
--               util.dropKeys, util.groupFind, util.tagKeyGrep; the Lua
--               lines they run in the comments there).  DoAutoLoad keeps
--               the sub it found per name: Perl's AUTOLOAD runs once per
--               sub, a stand-in calls DoAutoLoad every time.
--               Set8u/Set16u/Set32u take upstream's own signature,
--               `SetX(val [, dataPt, pos])` -- dataPt/pos optional.
--               new() loads @availableOptions through ClearOptions;
--               %Image::ExifTool::UserDefined::Options is
--               ExifTool.UserDefinedOptions.  The Win32::API and
--               Win32API::File calls of the MSWin32 branches are made
--               natively by lexiftool.sys (names in UTF-8, widened there):
--               `require Win32API::File` gives the facade's table of
--               CreateFileW/OsFHandleOpenFd/CloseHandle/GetFileAttributesW
--               and the constants they take, with which Open, Exists and
--               IsDirectory read as upstream (Open's "&=FD" open is
--               perl.open); Win32::API's GetFullPathNameW for
--               WindowsLongPath is get_full_path_name, CreateDirectoryW for
--               CreateDirectory is mkdir, and GetFileTime on the open handle
--               for GetFileTime's daylight savings workaround is
--               get_file_time (the FILETIME structs, unpacked here), which
--               ExtractInfo applies to the stat times on MSWin32 as
--               upstream.  SplitFileName uses File::Basename (the facade's
--               dirname/basename with $^O's rules); ConvertFileName and
--               InverseFileName recode with CharsetFileName.
--               Options('TimeZone') gives the object a time zone of its
--               own (perl.setObjectTimeZone over lexiftool.sys) where
--               upstream writes $ENV{TZ} and calls tzset for the whole
--               process; localtime, mktime and %Z follow it in the
--               object's calls, the environment stays untouched.  The
--               NoWarning expression is validated by compiling it with
--               PCRE2, so an invalid one is warned in PCRE2's words.  Warn
--               follows upstream (NoWarning, the 0x04 no-count bit).
--               ExtractInfo generates the ExifTool tags Now, NewGUID,
--               NewUUID, FileSequence and ProcessingTime (Time::HiRes is the
--               facade's, over lexiftool.sys) and the System tags BaseName,
--               FilePath and those of the SystemTags option as upstream,
--               the MSWin32 FileAttributes/ZoneIdentifier, the Linux
--               File::StatX FileCreateDate (statx/fstatx through
--               lexiftool.sys), and (darwin only) ResourceForkSize plus the
--               MDItem/XAttr/FileCreateDate call into MacOS.lua.  As
--               upstream, the System tags of an open file come from the
--               handle (stat FILEHANDLE is lexiftool.sys fstat): for `-`
--               those of the redirected file or of the pipe, and a
--               directory Open cannot open takes upstream's $isDir path.
--               ImageInfo, ParseArguments and ExtractInfo follow
--               ExifTool.pm line for line (ReEntry, the loop over
--               @fileTypes with %magicNumber, %moduleName, %weakMagic and
--               %processType, the warning counts, the Mac resource fork);
--               ParseArguments tells its arguments apart by perl.ref (a
--               scalar reference is { ref = 'SCALAR', value = DATA }, a
--               file handle a Lua file), @stat is perl.stat's table of
--               named fields.  The file ExtractInfo opens is closed at the
--               end of the sub, where Perl's local handle goes out of
--               scope (also after the FastScan >= 4 `last`); a handle the
--               caller passes in stays open.
--               DoProcessTIFF reads and writes (OutFile: a file or the
--               box { value = <carray> } of Writer.WriteTIFF), with the
--               header signature of an EXIF or RW2/RWL file kept for
--               writing. EncodeFileName returns the
--               (possibly recoded) name as a second value instead of changing
--               its argument; on Windows it reports the wide name and applies
--               WindowsLongPath as upstream (the wide name stays UTF-8).
--               AddCompositeTags/AddTagsToLookup as upstream: a module adds
--               its Composite tags to the one %Composite table while it
--               loads (passing its module table, since it is not yet in
--               package.loaded); BuildCompositeTags makes sure of Exif.lua's,
--               which upstream always has.  BuildCompositeTags follows
--               ExifTool.pm line for line (passes with @deferredTags,
--               %notBuilt, the per-index Require/Desire/Inhibit loop, SubDoc
--               documents, alternate files) and stores the hash of tag keys
--               (%tagKey, with COMP_KEYS), which GetValue converts lazily as
--               upstream; FoundTag runs the Composite RawConv on it with the
--               raw values (@val) as its value argument and the hash after
--               the tag name (returning that @val is returning the hash),
--               and a Composite ValueConv takes (self, @val, @prt, @raw),
--               its PrintConv (self, $val, @val, @prt, @raw).  A RawConv
--               sets the groups of its tag through $$self{grps}, as an
--               upstream CODE ref RawConv does (an eval'd one assigns
--               FoundTag's @grps, which a Lua function cannot reach).
--               GetValue, FoundTag, GetInfo and SetFoundTags follow
--               ExifTool.pm line for line: GetValue takes a group name in
--               front of the tag (GroupMatches over its duplicates) and
--               the list context as a 4th argument (Lua has no
--               wantarray); a conversion string '\$val' (CaptureOne,
--               ICC_Profile) stays as it is, GetValue turns it into a
--               scalar reference.  FoundTag has the IgnoreGroups option.
--               The UserParam option is ported with its tag table and the
--               '#'-parameters DoneExtract turns into tags; GetFileType has
--               its description form (%fileDescription); FoundTag keeps
--               HAS_DOC.  Open() fills a glob table (`$et->Open(\*FH,
--               $file)` is `et:Open(FH, file)` with `local FH = { }`, the
--               Lua file in FH.IO) and
--               ends in upstream's two-argument open (perl.open: STDIN/
--               STDOUT for '-', a pipe, " NAME\0").  The :Public
--               functions of Writer.pl the exiftool script imports
--               (GetAllTags, GetWritableTags, GetAllGroups)
--               and IsWritable/GetNewValues are AUTOLOAD stand-ins here too.
--               The .ExifTool_config block (upstream file scope) is
--               ExifTool.LoadConfigFiles, run by main after its -config scan
--               or else by the first new(); it looks the file up as upstream
--               (EXIFTOOL_HOME/HOME/HOMEDRIVE+HOMEPATH via perl.getenv, the
--               exe directory, "Config file not found"), preferring
--               lexiftool's own .lexiftool_config.  A config file is Lua
--               (doc/configuration.md): a chunk returning upstream's
--               UserDefined package variables as one table, which it puts
--               where the port reads them (ExifTool.UserDefined keyed by the
--               port's table names, ExifTool.UserDefinedTables,
--               UserDefinedOptions, UserDefinedArguments); Perl expression
--               strings in its conversions run through perl.eval, which
--               reaches the package's functions through ExifTool.evalFuncs
--               (as the -if and "${TAG;EXPR}" evals do; an unknown name in
--               Image::ExifTool goes to DoAutoLoad, as upstream's AUTOLOAD
--               does).  A Perl
--               config file is read as data by lexiftool.PerlConfig, which
--               hands the UserDefined variables it assigns to the same
--               apply step (a file with code warns "Config file not
--               supported by lexiftool (Perl code at line N: CONSTRUCT):
--               FILE" and is not used); new tables a config file defines in
--               another package are ExifTool.UserDefinedPackageTables, which
--               GetTagTable takes where the module has no table of the name,
--               as upstream's `unless (%$tableName)`.  A RawConv string
--               runs as upstream's `eval $conv`: a die is a warning.  The user-defined
--               Lenses and FileTypes blocks after the loop are part of
--               LoadConfigFiles.  GetTagTable adds %UserDefined tags as
--               upstream, and warns "Can't find table" for every table it
--               cannot find, in upstream's spelling of the name.
--               GetTagTable, SetupTagTable, AddTagToTable, TagTableKeys,
--               GetTagInfoList, GetTagList, GroupMatches, GetGroups,
--               SetNewGroups, ExpandFlags, Filter, ReadValue, SetFileType,
--               HDump, new, DoEscape, FindValue, ValidateImage,
--               GetTimeZone and IsFloat follow ExifTool.pm line for line.
--               GetTagTable takes the table name in the port's spelling
--               ('lexiftool.Exif.Main'): upstream's `%$tableName` is
--               tableByName, and SHORT_NAME, the default groups and
--               TAG_PREFIX come from upstream's spelling (perlTableName)
--               through upstream's regexes; new() loads the Exif table as
--               upstream.  GroupMatches takes Perl's list context as a
--               true 3rd argument (otherwise the first match) and matches
--               a group name as upstream's regex; GetTagList returns a new
--               list (the keys of an info hash in perl.keys order) and
--               sorts stably as Perl.  Filter, DoEscape and ValidateImage
--               return the changed value (no references to change it
--               through); IsFloat returns true/false and does not
--               translate a comma.  SetupTagTable visits the keys with
--               pairs (each tagInfo belongs to one table entry, so the
--               order cannot matter).
--               HandleTag, ProcessDirectory and ProcessBinaryData follow
--               ExifTool.pm line for line; the eval'd strings of their
--               tables are functions (SubDirectory Start/Base, Hook,
--               IsOffset), except a Format count expression, which runs
--               through perl.eval.  GetFileType takes Perl's calling
--               context as a third argument (GetFileTypeList is the list
--               context).  Init follows upstream, deleting every member
--               with a lower-case letter in its name.
--               ExtractInfo creates the ImageDataHash digest object for a
--               requested ImageDataHash as upstream (ImageHashType MD5,
--               SHA256 or SHA512) and DoneExtract stores its hex digest:
--               Digest::SHA->new is ExifTool.DigestSHA and Digest::MD5->new
--               is ExifTool.DigestMD5, both incremental digest objects of
--               the `digest` rock.  The member $$self{ImageDataHash}
--               shares its name with the ImageDataHash method: it is stored
--               through ExifTool.ImageDataHashMember, a wrapper that keeps
--               `self:ImageDataHash(...)` calling the method, and read with
--               rawget(self, 'ImageDataHash').
--------------------------------------------------------------------------------

-- Main module: the ExifTool object plus the shared read machinery
-- (FoundTag/GetValue/GetInfo, TIFF/EXIF dispatch, directory processing,
-- file system tags). Container/tag-table modules (Exif.lua, IPTC.lua,
-- ICC_Profile.lua) hold their own tables and processing routines and are
-- reached through the tag-table registry.
--
-- Call convention for primitives shared with the container modules: the
-- primitive readers (Get8u/Get16u/..., ReadValue, SetByteOrder) are module
-- statics. Ported modules call them as `et.Func(...)` (dot-style), which
-- resolves through the object metatable to the static without passing `self`;
-- the TestLib-facing statics keep their upstream dot-style signatures.

local perl = require('lexiftool.perl')
local print = perl.print
local tsort = perl.tsort
local sys = require('lexiftool.sys')
local util = require('lexiftool.util')
local unpack_ = perl.unpack
local pack = perl.pack
local substr = perl.substr
local carray = require('carray')
local sprintf = perl.sprintf
local localtime = perl.localtime
local gmtime = perl.gmtime
local strftime = perl.strftime
local RandomAccess = require('lexiftool.RandomAccess')
local lc, uc, ucfirst = perl.lc, perl.uc, perl.ucfirst
-- (local forward declarations, placed where Perl's own `sub X(...);`
--  prototype block sits near the top of ExifTool.pm -- Port notes above)
local loadModule
local allGroupsExifTool
local geoInfoGroups
local previewImageTagInfo
local purgeTags
local compositeID
local configTableNames
local unpackMotorola
local unpackIntel
local unpackRev
local readValueProc
local isRational
local formatSize
local fileTypes
local writeTypes
local noWriteFile
local onlyWriteFile
local createTypes
local moduleName
local magicNumber
local weakMagic
local processType
local charsetName
local loadAllTables
local fileTypeLookup
local fileDescription
local mimeType
local fileTypeExt
local allTables
local tableOrder
local isPC
local perlTableName
local tableByName
local singleList
local convErrorHandler
local evalRawConv
local valueRef
local valueLength
local grepTagCase, tagCaseInsert, tagCaseForget
local isConvList
local langCache
local loadLang
local byFileOrder
local fastFamily
local groupSpecs
local defaultWriteGroups
local utf8Cont
local configVars
local configTableName
local evalPackageFiles
local evalRequire
local evalList
local configConv
local configConvFields
local configTagInfo
local applyConfig
local configRequire
local configEnv
local isLuaConfig
local loadLuaConfig
local getExeDir
local markerLenBytes
local lastIndex
local CompositeKeys
local HashMember
local zlibErrMsg
local compactOpt
local xmpShorthandOpt
local optionExists
local currentByteOrder
local availableOptions
local swapBytes, swapWords
local ratNumer, ratDenom
local configLoaded
local optionLc
local Win32API_File     -- (Win32API::File, loaded by the require below)
local k32GetFullPathName
local k32CreateDir
local k32GetFileTime

-- Load a ported container module by its short name ('Exif', 'IPTC', ...).
-- Mirror of upstream's lazy `eval "require $module"` in GetTagTable: modules
-- load on first use (require caches them via package.loaded), and a name that
-- doesn't map to a ported module yields nil instead of an error.
function loadModule(modName)
    local ok, mod = pcall(require, 'lexiftool.' .. modName)
    if ok then return mod end
    return nil
end

local ExifTool = {}
ExifTool.__index = ExifTool
ExifTool.__perlClass = 'Image::ExifTool'    -- (port: what `ref $self` says, see perl.eval)

-- Perl truthiness lives in the facade (perl.truthy), like every other Perl
-- primitive. The local alias is kept because this file alone tests it dozens
-- of times, and ExifTool.perlTruthy because the ported modules reach it that
-- way -- the same shape as ExifTool.md5 or ExifTool.inflate.
local perlTruthy = perl.truthy
local abs, int = perl.abs, perl.int
ExifTool.perlTruthy = perlTruthy

-- $Image::ExifTool::MWG::strict, as the Exif/IPTC/Photoshop/XMP readers
-- test it (Exif.pm:6316, IPTC.pm:1086, Photoshop.pm:1029, XMP.pm:4286).
-- A Perl package variable reads as undef while MWG.pm is not loaded; a
-- Lua module field only exists once the module is, and requiring
-- lexiftool.MWG from here would load it for every file and reorder the
-- Composite builds (BuildCompositeTags goes by package.loaded) -- so look
-- the module up instead of requiring it.
function ExifTool.MWGstrict()
    local MWG = package.loaded['lexiftool.MWG']
    return type(MWG) == 'table' and perlTruthy(MWG.strict)
end

-- (port helpers for the tag tables: upstream decides these by searching the
--  eval strings for a variable name; the port's expressions are functions,
--  so the answer is kept as data next to them -- set by these wrappers, read
--  where upstream searches the string: GetTagInfo, MakerNotes LocateIFD and
--  WriteExif)
ExifTool.valueConditions = setmetatable({}, { __mode = 'k' })  -- Condition uses $valPt/$format/$count
ExifTool.startBases      = setmetatable({}, { __mode = 'k' })  -- Base uses $start
ExifTool.valuePtrStarts  = setmetatable({}, { __mode = 'k' })  -- Start uses $valuePtr
function ExifTool.valueCondition(fn) ExifTool.valueConditions[fn] = true; return fn end
function ExifTool.startBase(fn)      ExifTool.startBases[fn]      = true; return fn end
function ExifTool.valuePtrStart(fn)  ExifTool.valuePtrStarts[fn]  = true; return fn end

local VERSION = '13.72'
local RELEASE = ''

-- Package-level version constants (mirror of $Image::ExifTool::VERSION /
-- $Image::ExifTool::RELEASE); used by the test harness tolerance rules.
ExifTool.VERSION = VERSION
ExifTool.RELEASE = ''

-- Port-only: the module's own release, the Lua convention (digest._VERSION,
-- lfs._VERSION, ...), independent of the ExifTool.VERSION/RELEASE pair
-- above, and the one source of src/lexiftool/main.lua's portVersion. In
-- this order:
--   1. the build's git-describe identity, baked in by the launcher/build
--      script as _G.LEXIFTOOL_PORT_VERSION (CONTRIBUTING.md "Configuration");
--   2. for a LuaRocks install, "<rock version> (LuaRocks)": luarocks'
--      "builtin" build type has no step to bake an identity in, but the
--      rockspec compiles lexiftool.util with the define
--      LEXIFTOOL_ROCK_VERSION=<rock version>, which util.c exports as the
--      string util.rockVersion (absent in every other build);
--   3. "Unknown" (a bare source checkout).
ExifTool._VERSION = _G.LEXIFTOOL_PORT_VERSION
                    or (util.rockVersion and util.rockVersion .. ' (LuaRocks)')
                    or 'Unknown'

-- Current byte order ('II' or 'MM'), module-level state as in the Perl
-- original (set with $swapBytes/%unpackStd in the :DataAccess block below)

-- language names
-- (upstream package variable %langName, read by TagInfoXML.pm's
--  WriteLangModule -- published the same way as @langs)
ExifTool.langName = {
    cs = 'Czech (Čeština)',
    de = 'German (Deutsch)',
    en = 'English',
    en_ca = 'Canadian English',
    en_gb = 'British English',
    es = 'Spanish (Español)',
    fi = 'Finnish (Suomi)',
    fr = 'French (Français)',
    it = 'Italian (Italiano)',
    ja = 'Japanese (日本語)',
    ko = 'Korean (한국어)',
    nl = 'Dutch (Nederlands)',
    pl = 'Polish (Polski)',
    ru = 'Russian (Русский)',
    sk = 'Slovak (Slovenčina)',
    sv = 'Swedish (Svenska)',
   ['tr']= 'Turkish (Türkçe)',
    zh_cn = 'Simplified Chinese (简体中文)',
    zh_tw = 'Traditional Chinese (繁體中文)',
}

-- file types that we can write (edit)
-- (upstream @writeTypes; the port's own write path covers only part of this
--  list, but the list itself is what -listwf reports)
writeTypes = {
    'JPEG', 'TIFF', 'GIF', 'CRW', 'MRW', 'ORF', 'RAF', 'RAW', 'PNG', 'MIE',
    'PSD', 'XMP', 'PPM', 'EPS', 'X3F', 'PS', 'PDF', 'ICC', 'VRD', 'DR4',
    'JP2', 'JXL', 'EXIF', 'AI', 'AIT', 'IND', 'MOV', 'EXV', 'FLIF', 'RIFF',
}

-- file extensions that we can't write for various base types
-- (See here for 3FR reason: https://exiftool.org/forum/index.php?msg=17570, and
--  here for why it was allowed again: https://github.com/exiftool/exiftool/issues/476)
noWriteFile = {
    TIFF = { 'DCR', 'K25', 'KDC', 'SRF' },
    XMP  = { 'SVG', 'INX', 'NXD' },
    JP2  = { 'J2C', 'JPC' },
    MOV  = { 'INSV' },
}
-- file extensions that we can only write for various base types
onlyWriteFile = { RIFF = { 'WEBP' } }

-- file types that we can create from scratch
-- - must update CanCreate() documentation if this list is changed!
createTypes = { XMP = 1, ICC = 1, MIE = 1, VRD = 1, DR4 = 1, EXIF = 1, EXV = 1 }
-- (published like upstream's package variables @fileTypes and %noWriteFile,
--  which Writer.pl's WriteInfo reads)

-- file type lookup for all recognized file extensions (upper case)
-- (if extension may be more than one type, the type is a list where
--  the writable type should come first if it exists)
-- (a value that is a plain string is an alias pointing at another key,
--  resolved recursively, as in upstream; otherwise it's {Type, Desc}, where
--  Type is a string or, for extensions with more than one type, a list)
fileTypeLookup = {
    ['360']     = {'MOV',     'GoPro 360 video'},
    ['3FR']     = {'TIFF',    'Hasselblad RAW format'},
    ['3G2']     = {'MOV',     '3rd Gen. Partnership Project 2 audio/video'},
    ['3GP']     = {'MOV',     '3rd Gen. Partnership Project audio/video'},
    ['3GP2']    = '3G2',
    ['3GPP']    = '3GP',
    ['7Z']      = {'7Z',      '7z archive'},
    A           = {'EXE',     'Static library'},
    AA          = {'AA',      'Audible Audiobook'},
    AAC         = {'AAC',     'Advanced Audio Coding'},
    AAE         = {'PLIST',   'Apple edit information'},
    AAX         = {'MOV',     'Audible Enhanced Audiobook'},
    ACR         = {'DICOM',   'American College of Radiology ACR-NEMA'},
    ACFM        = {'Font',    'Adobe Composite Font Metrics'},
    AFM         = {'Font',    'Adobe Font Metrics'},
    AMFM        = {'Font',    'Adobe Multiple Master Font Metrics'},
    AI          = {{'PDF', 'PS'}, 'Adobe Illustrator'},
    AIF         = 'AIFF',
    AIFC        = {'AIFF',    'Audio Interchange File Format Compressed'},
    AIFF        = {'AIFF',    'Audio Interchange File Format'},
    AIT         = 'AI',
    ALIAS       = {'ALIAS',   'MacOS file alias'},
    APE         = {'APE',     'Monkey\'s Audio format'},
    APNG        = {'PNG',     'Animated Portable Network Graphics'},
    ARW         = {'TIFF',    'Sony Alpha RAW format'},
    ARQ         = {'TIFF',    'Sony Alpha Pixel-Shift RAW format'},
    ASF         = {'ASF',     'Microsoft Advanced Systems Format'},
    AVC         = {'AVC',     'Advanced Video Connection'}, -- (extensions are actually _AU,_AD,_IM,_ID)
    AVI         = {'RIFF',    'Audio Video Interleaved'},
    AVIF        = {'MOV',     'AV1 Image File Format'},
    AZW         = 'MOBI', -- (see http://wiki.mobileread.com/wiki/AZW)
    AZW3        = 'MOBI',
    BMP         = {'BMP',     'Windows Bitmap'},
    BPG         = {'BPG',     'Better Portable Graphics'},
    BTF         = {'BTF',     'Big Tagged Image File Format'}, -- #(unofficial)
    BZ2         = {'BZ2',     'BZIP2 archive'},
    CAP         = 'PCAP',
    C2PA        = {'JUMBF',   'Coalition for Content Provenance and Authenticity'},
    CHM         = {'CHM',     'Microsoft Compiled HTML format'},
    CIFF        = {'CRW',     'Camera Image File Format'},
    COS         = {'COS',     'Capture One Settings'},
    CR2         = {'TIFF',    'Canon RAW 2 format'},
    CR3         = {'MOV',     'Canon RAW 3 format'},
    CRM         = {'MOV',     'Canon RAW Movie'},
    CRW         = {'CRW',     'Canon RAW format'},
    CS1         = {'PSD',     'Sinar CaptureShop 1-Shot RAW'},
    CSV         = {'TXT',     'Comma-Separated Values'},
    CUR         = {'ICO',     'Windows Cursor'},
    CZI         = {'CZI',     'Zeiss Integrated Software RAW'},
    DC3         = 'DICM',
    DCM         = 'DICM',
    DCP         = {'TIFF',    'DNG Camera Profile'},
    DCR         = {'TIFF',    'Kodak Digital Camera RAW'},
    DCX         = {'DCX',     'Multi-page PC Paintbrush'},
    DEX         = {'DEX',     'Dalvik Executable format'},
    DFONT       = {'Font',    'Macintosh Data fork Font'},
    DIB         = {'BMP',     'Device Independent Bitmap'},
    DIC         = 'DICM',
    DICM        = {'DICOM',   'Digital Imaging and Communications in Medicine'},
    DIR         = {'DIR',     'Directory'},
    DIVX        = {'ASF',     'DivX media format'},
    DJV         = 'DJVU',
    DJVU        = {'AIFF',    'DjVu image'},
    DLL         = {'EXE',     'Windows Dynamic Link Library'},
    DNG         = {'TIFF',    'Digital Negative'},
    DOC         = {'FPX',     'Microsoft Word Document'},
    DOCM        = {{'ZIP', 'FPX'}, 'Office Open XML Document Macro-enabled'},
    -- Note: I have seen a password-protected DOCX file which was FPX-like, so I assume
    -- that any other MS Office file could be like this too.  The only difference is
    -- that the ZIP and FPX formats are checked first, so if this is wrong, no biggie.
    DOCX        = {{'ZIP', 'FPX'}, 'Office Open XML Document'},
    DOT         = {'FPX',     'Microsoft Word Template'},
    DOTM        = {{'ZIP', 'FPX'}, 'Office Open XML Document Template Macro-enabled'},
    DOTX        = {{'ZIP', 'FPX'}, 'Office Open XML Document Template'},
    DPX         = {'DPX',     'Digital Picture Exchange'},
    DR4         = {'DR4',     'Canon VRD version 4 Recipe'},
    DS2         = {'DSS',     'Digital Speech Standard 2'},
    DSF         = {'DSF',     'DSF Stream File'},
    DSS         = {'DSS',     'Digital Speech Standard'},
    DV          = {'DV',      'Digital Video'},
    DVB         = {'MOV',     'Digital Video Broadcasting'},
    ['DVR-MS']  = {'ASF',     'Microsoft Digital Video recording'},
    DWF         = {'DWF',     'Autodesk drawing (Design Web Format)'},
    DWG         = {'DWG',     'AutoCAD Drawing'},
    DYLIB       = {'EXE',     'Mach-O Dynamic Link Library'},
    DXF         = {'DXF',     'AutoCAD Drawing Exchange Format'},
    EIP         = {'ZIP',     'Capture One Enhanced Image Package'},
    EPS         = {'EPS',     'Encapsulated PostScript Format'},
    EPS2        = 'EPS',
    EPS3        = 'EPS',
    EPSF        = 'EPS',
    EPUB        = {'ZIP',     'Electronic Publication'},
    ERF         = {'TIFF',    'Epson Raw Format'},
    EXE         = {'EXE',     'Windows executable file'},
    EXR         = {'EXR',     'Open EXR'},
    EXIF        = {'EXIF',    'Exchangable Image File Metadata'},
    EXV         = {'EXV',     'Exiv2 metadata'},
    F4A         = {'MOV',     'Adobe Flash Player 9+ Audio'},
    F4B         = {'MOV',     'Adobe Flash Player 9+ audio Book'},
    F4P         = {'MOV',     'Adobe Flash Player 9+ Protected'},
    F4V         = {'MOV',     'Adobe Flash Player 9+ Video'},
    FFF         = {{'TIFF', 'FLIR'}, 'Hasselblad Flexible File Format'},
    FIT         = {'FIT',     'Garmin Flexible and Interoperable data Transfer'}, -- (note that FITS files may also have .FIT extension)
    FITS        = {'FITS',    'Flexible Image Transport System'},
    FLAC        = {'FLAC',    'Free Lossless Audio Codec'},
    FLA         = {'FPX',     'Macromedia/Adobe Flash project'},
    FLIF        = {'FLIF',    'Free Lossless Image Format'},
    FLIR        = {'FLIR',    'FLIR File Format'}, -- (not an actual extension)
    FLV         = {'FLV',     'Flash Video'},
    FPF         = {'FPF',     'FLIR Public image Format'},
    FPX         = {'FPX',     'FlashPix'},
    GIF         = {'GIF',     'Compuserve Graphics Interchange Format'},
    GLV         = {'MOV',     'Garmin Low-resolution Video'},
    GPR         = {'TIFF',    'General Purpose RAW'}, -- https://gopro.github.io/gpr/
    GZ          = 'GZIP',
    GZIP        = {'GZIP',    'GNU ZIP compressed archive'},
    HDP         = {'TIFF',    'Windows HD Photo'},
    HDR         = {'HDR',     'Radiance RGBE High Dynamic Range'},
    HEIC        = {'MOV',     'High Efficiency Image Format still image'},
    HEIF        = {'MOV',     'High Efficiency Image Format'},
    HIF         = 'HEIF',
    HTM         = 'HTML',
    HTML        = {'HTML',    'HyperText Markup Language'},
    ICAL        = 'ICS',
    ICC         = {'ICC',     'International Color Consortium'},
    ICM         = 'ICC',
    ICO         = {'ICO',     'Windows Icon'},
    ICS         = {'VCard',   'iCalendar Schedule'},
    IDML        = {'ZIP',     'Adobe InDesign Markup Language'},
    IIQ         = {'TIFF',    'Phase One Intelligent Image Quality RAW'},
    IND         = {'IND',     'Adobe InDesign'},
    INDD        = {'IND',     'Adobe InDesign Document'},
    INDT        = {'IND',     'Adobe InDesign Template'},
    INSV        = {'MOV',     'Insta360 Video'},
    INSP        = {'JPEG',    'Insta360 Picture'},
    INX         = {'XMP',     'Adobe InDesign Interchange'},
    ISO         = {'ISO',     'ISO 9660 disk image'},
    ITC         = {'ITC',     'iTunes Cover Flow'},
    J2C         = {'JP2',     'JPEG 2000 codestream'},
    J2K         = 'J2C',
    JNG         = {'PNG',     'JPG Network Graphics'},
    JP2         = {'JP2',     'JPEG 2000 file'},
    -- JP4? - looks like a JPEG but the image data is different
    JPC         = 'J2C',
    JPE         = 'JPEG',
    JPEG        = {'JPEG',    'Joint Photographic Experts Group'},
    JPH         = {'JP2',     'High-throughput JPEG 2000'},
    JPF         = 'JP2',
    JPG         = 'JPEG',
    JPM         = {'JP2',     'JPEG 2000 compound image'},
    JPS         = {'JPEG',    'JPEG Stereo image'},
    JPX         = {'JP2',     'JPEG 2000 with extensions'},
    JSON        = {'JSON',    'JavaScript Object Notation'},
    JUMBF       = {'JUMBF',   'JPEG Universal Metadata Box Format'},
    JXL         = {'JXL',     'JPEG XL'},
    JXR         = {'TIFF',    'JPEG XR'},
    K25         = {'TIFF',    'Kodak DC25 RAW'},
    KDC         = {'TIFF',    'Kodak Digital Camera RAW'},
    KEY         = {'ZIP',     'Apple Keynote presentation'},
    KTH         = {'ZIP',     'Apple Keynote Theme'},
    KVAR        = {'KVAR',    'Kandao Video Asset Resource'}, -- #PH (NC)
    LA          = {'RIFF',    'Lossless Audio'},
    LFP         = {'LFP',     'Lytro Light Field Picture'},
    LFR         = 'LFP', -- (Light Field RAW)
    LIF         = {'LIF',     'Leica Image File'},
    LNK         = {'LNK',     'Windows shortcut'},
    LRF         = {'MOV',     'Low-Resolution video File'}, -- (DJI)
    LRI         = {'LRI',     'Light RAW'},
    LRV         = {'MOV',     'Low-Resolution Video'}, -- (GoPro)
    M2T         = 'M2TS',
    M2TS        = {'M2TS',    'MPEG-2 Transport Stream'},
    M2V         = {'MPEG',    'MPEG-2 Video'},
    M4A         = {'MOV',     'MPEG-4 Audio'},
    M4B         = {'MOV',     'MPEG-4 audio Book'},
    M4P         = {'MOV',     'MPEG-4 Protected'},
    M4V         = {'MOV',     'MPEG-4 Video'},
    MACOS       = {'MacOS',   'MacOS ._ sidecar file'},
    MAX         = {'FPX',     '3D Studio MAX'},
    MEF         = {'TIFF',    'Mamiya (RAW) Electronic Format'},
    MIE         = {'MIE',     'Meta Information Encapsulation format'},
    MIF         = 'MIFF',
    MIF3        = {'MOV',     'Multi-Image Format v3'}, -- (not an actual extension)
    MIFF        = {'MIFF',    'Magick Image File Format'},
    MKA         = {'MKV',     'Matroska Audio'},
    MKS         = {'MKV',     'Matroska Subtitle'},
    MKV         = {'MKV',     'Matroska Video'},
    MNG         = {'PNG',     'Multiple-image Network Graphics'},
    MOBI        = {'PDB',     'Mobipocket electronic book'},
    MODD        = {'PLIST',   'Sony Picture Motion metadata'},
    MOI         = {'MOI',     'MOD Information file'},
    MOS         = {'TIFF',    'Creo Leaf Mosaic'},
    MOV         = {'MOV',     'Apple QuickTime movie'},
    MP3         = {'MP3',     'MPEG-1 Layer 3 audio'},
    MP4         = {'MOV',     'MPEG-4 video'},
    MPC         = {'MPC',     'Musepack Audio'},
    MPEG        = {'MPEG',    'MPEG-1 or MPEG-2 audio/video'},
    MPG         = 'MPEG',
    MPO         = {'JPEG',    'Extended Multi-Picture format'},
    MQV         = {'MOV',     'Sony Mobile Quicktime Video'},
    MRC         = {'MRC',     'Medical Research Council image'},
    MRW         = {'MRW',     'Minolta RAW format'},
    MSF3        = {'MOV',     'Multi-Sequence Format v3'}, -- (not an actual extension)
    MTS         = 'M2TS',
    MXF         = {'MXF',     'Material Exchange Format'},
    -- NDPI = {'TIFF', 'Hamamatsu NanoZoomer Digital Pathology Image'},
    NEF         = {'TIFF',    'Nikon (RAW) Electronic Format'},
    NEWER       = 'COS',
    NKA         = {'NKA',     'Nikon NX Studio Adjustments'},
    NKSC        = {'XMP',     'Nikon Sidecar'},
    NMBTEMPLATE = {'ZIP',     'Apple Numbers Template'},
    NRW         = {'TIFF',    'Nikon RAW (2)'},
    NUMBERS     = {'ZIP',     'Apple Numbers spreadsheet'},
    NXD         = {'XMP',     'Nikon NX-D Settings'},
    O           = {'EXE',     'Relocatable Object'},
    ODB         = {'ZIP',     'Open Document Database'},
    ODC         = {'ZIP',     'Open Document Chart'},
    ODF         = {'ZIP',     'Open Document Formula'},
    ODG         = {'ZIP',     'Open Document Graphics'},
    ODI         = {'ZIP',     'Open Document Image'},
    ODP         = {'ZIP',     'Open Document Presentation'},
    ODS         = {'ZIP',     'Open Document Spreadsheet'},
    ODT         = {'ZIP',     'Open Document Text file'},
    OFR         = {'RIFF',    'OptimFROG audio'},
    OGG         = {'OGG',     'Ogg Vorbis audio file'},
    OGV         = {'OGG',     'Ogg Video file'},
    ONP         = {'JSON',    'ON1 Presets'},
    OPUS        = {'OGG',     'Ogg Opus audio file'},
    ORF         = {'ORF',     'Olympus RAW format'},
    ORI         = 'ORF',
    OTF         = {'Font',    'Open Type Font'},
    PAC         = {'RIFF',    'Lossless Predictive Audio Compression'},
    PAGES       = {'ZIP',     'Apple Pages document'},
    PBM         = {'PPM',     'Portable BitMap'},
    PCAP        = {'PCAP',    'Packet Capture'},
    PCAPNG      = {'PCAP',    'Packet Capture Next Generation'},
    PCD         = {'PCD',     'Kodak Photo CD Image Pac'},
    PCT         = 'PICT',
    PCX         = {'PCX',     'PC Paintbrush'},
    PDB         = {'PDB',     'Palm Database'},
    PDF         = {'PDF',     'Adobe Portable Document Format'},
    PEF         = {'TIFF',    'Pentax (RAW) Electronic Format'},
    PFA         = {'Font',    'PostScript Font ASCII'},
    PFB         = {'Font',    'PostScript Font Binary'},
    PFM         = {{'Font', 'PFM2'}, 'Printer Font Metrics'}, -- (description is overridden for Portable FloatMap images)
    PGF         = {'PGF',     'Progressive Graphics File'},
    PGM         = {'PPM',     'Portable Gray Map'},
    PHP         = {'PHP',     'PHP Hypertext Preprocessor'},
    PHP3        = 'PHP',
    PHP4        = 'PHP',
    PHP5        = 'PHP',
    PHPS        = 'PHP',
    PHTML       = 'PHP',
    PICT        = {'PICT',    'Apple PICTure'},
    PLIST       = {'PLIST',   'Apple Property List'},
    PMP         = {'PMP',     'Sony DSC-F1 Cyber-Shot PMP'}, -- should stand for Proprietery Metadata Package ;)
    PNG         = {'PNG',     'Portable Network Graphics'},
    POT         = {'FPX',     'Microsoft PowerPoint Template'},
    POTM        = {{'ZIP', 'FPX'}, 'Office Open XML Presentation Template Macro-enabled'},
    POTX        = {{'ZIP', 'FPX'}, 'Office Open XML Presentation Template'},
    PPAM        = {{'ZIP', 'FPX'}, 'Office Open XML Presentation Addin Macro-enabled'},
    PPAX        = {{'ZIP', 'FPX'}, 'Office Open XML Presentation Addin'},
    PPM         = {'PPM',     'Portable Pixel Map'},
    PPS         = {'FPX',     'Microsoft PowerPoint Slideshow'},
    PPSM        = {{'ZIP', 'FPX'}, 'Office Open XML Presentation Slideshow Macro-enabled'},
    PPSX        = {{'ZIP', 'FPX'}, 'Office Open XML Presentation Slideshow'},
    PPT         = {'FPX',     'Microsoft PowerPoint Presentation'},
    PPTM        = {{'ZIP', 'FPX'}, 'Office Open XML Presentation Macro-enabled'},
    PPTX        = {{'ZIP', 'FPX'}, 'Office Open XML Presentation'},
    PRC         = {'PDB',     'Palm Database'},
    PS          = {'PS',      'PostScript'},
    PS2         = 'PS',
    PS3         = 'PS',
    PSB         = {'PSD',     'Photoshop Large Document'},
    PSD         = {'PSD',     'Photoshop Document'},
    PSDT        = {'PSD',     'Photoshop Document Template'},
    PSP         = {'PSP',     'Paint Shop Pro'},
    PSPFRAME    = 'PSP',
    PSPIMAGE    = 'PSP',
    PSPSHAPE    = 'PSP',
    PSPTUBE     = 'PSP',
    QIF         = 'QTIF',
    QT          = 'MOV',
    QTI         = 'QTIF',
    QTIF        = {'QTIF',    'QuickTime Image File'},
    R3D         = {'R3D',     'Redcode RAW Video'},
    RA          = {'Real',    'Real Audio'},
    RAF         = {'RAF',     'FujiFilm RAW Format'},
    RAM         = {'Real',    'Real Audio Metafile'},
    RAR         = {'RAR',     'RAR Archive'},
    RAW         = {{'RAW', 'TIFF'}, 'Kyocera Contax N Digital RAW or Panasonic RAW'},
    RIF         = 'RIFF',
    RIFF        = {'RIFF',    'Resource Interchange File Format'},
    RM          = {'Real',    'Real Media'},
    RMVB        = {'Real',    'Real Media Variable Bitrate'},
    RPM         = {'Real',    'Real Media Plug-in Metafile'},
    RSRC        = {'RSRC',    'Mac OS Resource'},
    RTF         = {'RTF',     'Rich Text Format'},
    RV          = {'Real',    'Real Video'},
    RW2         = {'TIFF',    'Panasonic RAW 2'},
    RWL         = {'TIFF',    'Leica RAW'},
    RWZ         = {'RWZ',     'Rawzor compressed image'},
    SEQ         = {'FLIR',    'FLIR image Sequence'},
    SKETCH      = {'ZIP',     'Sketch design file'},
    SO          = {'EXE',     'Shared Object file'},
    SR2         = {'TIFF',    'Sony RAW Format 2'},
    SRF         = {'TIFF',    'Sony RAW Format'},
    SRW         = {'TIFF',    'Samsung RAW format'},
    SVG         = {'XMP',     'Scalable Vector Graphics'},
    SWF         = {'SWF',     'Shockwave Flash'},
    TAR         = {'TAR',     'TAR archive'},
    THM         = {'JPEG',    'Thumbnail'},
    THMX        = {{'ZIP', 'FPX'}, 'Office Open XML Theme'},
    TIF         = 'TIFF',
    TIFF        = {'TIFF',    'Tagged Image File Format'},
    TNEF        = {'TNEF',    'Transport Neural Encapsulation Format'}, -- (actual extension is .DAT)
    TORRENT     = {'Torrent', 'BitTorrent description file'},
    TS          = 'M2TS',
    TTC         = {'Font',    'True Type Font Collection'},
    TTF         = {'Font',    'True Type Font'},
    TUB         = 'PSP',
    TXT         = {'TXT',     'Text file'},
    URL         = {'LNK',     'Windows shortcut URL'},
    VCARD       = {'VCard',   'Virtual Card'},
    VCF         = 'VCARD',
    VOB         = {'MPEG',    'Video Object'},
    VNT         = {{'FPX', 'VCard'}, 'Scene7 Vignette or V-Note text file'},
    VRD         = {'VRD',     'Canon VRD Recipe Data'},
    VSD         = {'FPX',     'Microsoft Visio Drawing'},
    WAV         = {'RIFF',    'WAVeform (Windows digital audio)'},
    WDP         = {'TIFF',    'Windows Media Photo'},
    WEBM        = {'MKV',     'Google Web Movie'},
    WEBP        = {'RIFF',    'Google Web Picture'},
    WMA         = {'ASF',     'Windows Media Audio'},
    WMF         = {'WMF',     'Windows Metafile Format'},
    WMV         = {'ASF',     'Windows Media Video'},
    WV          = {'WV',      'WavPack Audio'},
    WVP         = 'WV',
    X3F         = {'X3F',     'Sigma RAW format'},
    XCF         = {'XCF',     'GIMP native image format'},
    XHTML       = {'HTML',    'Extensible HyperText Markup Language'},
    XISF        = {'XISF',    'Extensible Image Serialization Format'},
    XLA         = {'FPX',     'Microsoft Excel Add-in'},
    XLAM        = {{'ZIP', 'FPX'}, 'Office Open XML Spreadsheet Add-in Macro-enabled'},
    XLS         = {'FPX',     'Microsoft Excel Spreadsheet'},
    XLSB        = {{'ZIP', 'FPX'}, 'Office Open XML Spreadsheet Binary'},
    XLSM        = {{'ZIP', 'FPX'}, 'Office Open XML Spreadsheet Macro-enabled'},
    XLSX        = {{'ZIP', 'FPX'}, 'Office Open XML Spreadsheet'},
    XLT         = {'FPX',     'Microsoft Excel Template'},
    XLTM        = {{'ZIP', 'FPX'}, 'Office Open XML Spreadsheet Template Macro-enabled'},
    XLTX        = {{'ZIP', 'FPX'}, 'Office Open XML Spreadsheet Template'},
    XMP         = {'XMP',     'Extensible Metadata Platform'},
    VSDX        = {'ZIP',     'Visio Diagram Document'},
    WOFF        = {'Font',    'Web Open Font Format'},
    WOFF2       = {'Font',    'Web Open Font Format 2'},
    WPG         = {'WPG',     'WordPerfect Graphics'},
    WTV         = {'WTV',     'Windows recorded TV show'},
    ZIP         = {'ZIP',     'ZIP archive'},
}
-- (upstream %fileTypeLookup is a package variable; Validate.pm reads it as
--  $Image::ExifTool::fileTypeLookup{$fileExt}, so publish it here too)
ExifTool.fileTypeLookup = fileTypeLookup

-- typical extension for each file type (if different than FileType)
-- - case is not significant
fileTypeExt = {
    ['Canon 1D RAW'] = 'tif',
    DICOM            = 'dcm',
    FLIR             = 'fff',
    GZIP             = 'gz',
    JPEG             = 'jpg',
    M2TS             = 'mts',
    MPEG             = 'mpg',
    TIFF             = 'tif',
    VCard            = 'vcf',
}

-- descriptions for file types not found in above file extension lookup
fileDescription = {
    DICOM = 'Digital Imaging and Communications in Medicine',
    XML   = 'Extensible Markup Language',
    ['Win32 EXE'] = 'Windows 32-bit Executable',
    ['Win32 DLL'] = 'Windows 32-bit Dynamic Link Library',
    ['Win64 EXE'] = 'Windows 64-bit Executable',
    ['Win64 DLL'] = 'Windows 64-bit Dynamic Link Library',
    VNote = 'V-Note document',
}

-- MIME types for applicable file types above
-- (missing entries default to 'application/unknown', but note that other MIME
--  types may be specified by some modules, eg. QuickTime.pm and RIFF.pm)
mimeType = {
    -- (binary PLIST format is 'application/x-plist', recognized at run time
    -- by ProcessPLIST via SetFileType())
    ['3FR']          = 'image/x-hasselblad-3fr',
    ['7Z']           = 'application/x-7z-compressed',
    AA               = 'audio/audible',
    AAC              = 'audio/aac',
    AAE              = 'application/vnd.apple.photos',
    AI               = 'application/vnd.adobe.illustrator',
    AIFF             = 'audio/x-aiff',
    ALIAS            = 'application/x-macos',
    APE              = 'audio/x-monkeys-audio',
    APNG             = 'image/apng',
    ASF              = 'video/x-ms-asf',
    ARW              = 'image/x-sony-arw',
    BMP              = 'image/bmp',
    BPG              = 'image/bpg',
    BTF              = 'image/x-tiff-big', -- #(NC) (ref http://www.asmail.be/msg0055371937.html)
    BZ2              = 'application/bzip2',
    C2PA             = 'application/c2pa',
    ['Canon 1D RAW'] = 'image/x-raw', -- # (uses .TIF file extension)
    CHM              = 'application/x-chm',
    COS              = 'application/octet-stream', -- #PH (NC)
    CR2              = 'image/x-canon-cr2',
    CR3              = 'image/x-canon-cr3',
    CRM              = 'video/x-canon-crm',
    CRW              = 'image/x-canon-crw',
    CSV              = 'text/csv',
    CUR              = 'image/x-cursor', -- #PH (NC)
    CZI              = 'image/x-zeiss-czi', -- #PH (NC)
    DCP              = 'application/octet-stream', -- #PH (NC)
    DCR              = 'image/x-kodak-dcr',
    DCX              = 'image/dcx',
    DEX              = 'application/octet-stream',
    DFONT            = 'application/x-dfont',
    DICOM            = 'application/dicom',
    DIVX             = 'video/divx',
    DJVU             = 'image/vnd.djvu',
    DNG              = 'image/x-adobe-dng',
    DOC              = 'application/msword',
    DOCM             = 'application/vnd.ms-word.document.macroEnabled.12',
    DOCX             = 'application/vnd.openxmlformats-officedocument.wordprocessingml.document',
    DOT              = 'application/msword',
    DOTM             = 'application/vnd.ms-word.template.macroEnabledTemplate',
    DOTX             = 'application/vnd.openxmlformats-officedocument.wordprocessingml.template',
    DPX              = 'image/x-dpx',
    DR4              = 'application/octet-stream', -- #PH (NC)
    DS2              = 'audio/x-ds2',
    DSF              = 'audio/x-dsf',
    DSS              = 'audio/x-dss',
    DV               = 'video/x-dv',
    ['DVR-MS']       = 'video/x-ms-dvr',
    DWF              = 'model/vnd.dwf',
    DWG              = 'image/vnd.dwg',
    DXF              = 'application/dxf',
    EIP              = 'application/x-captureone', -- #(NC)
    EPS              = 'application/postscript',
    ERF              = 'image/x-epson-erf',
    EXE              = 'application/octet-stream',
    EXR              = 'image/x-exr',
    EXV              = 'image/x-exv',
    FFF              = 'image/x-hasselblad-fff',
    FIT              = 'application/fit',
    FITS             = 'image/fits',
    FLA              = 'application/vnd.adobe.fla',
    FLAC             = 'audio/flac',
    FLIF             = 'image/flif',
    FLIR             = 'image/x-flir-fff', -- #PH (NC)
    FLV              = 'video/x-flv',
    Font             = 'application/x-font-type1', -- # covers PFA, PFB and PFM (not sure about PFM)
    FPF              = 'image/x-flir-fpf', -- #PH (NC)
    FPX              = 'image/vnd.fpx',
    GIF              = 'image/gif',
    GPR              = 'image/x-gopro-gpr',
    GZIP             = 'application/x-gzip',
    HDP              = 'image/vnd.ms-photo',
    HDR              = 'image/vnd.radiance',
    HTML             = 'text/html',
    ICC              = 'application/vnd.iccprofile',
    ICO              = 'image/x-icon', -- #PH (NC)
    ICS              = 'text/calendar',
    IDML             = 'application/vnd.adobe.indesign-idml-package',
    IIQ              = 'image/x-raw',
    IND              = 'application/x-indesign',
    INX              = 'application/x-indesign-interchange', -- #PH (NC)
    ISO              = 'application/x-iso9660-image',
    ITC              = 'application/itunes',
    J2C              = 'image/x-j2c', -- #PH (NC)
    JNG              = 'image/jng',
    JP2              = 'image/jp2',
    JPEG             = 'image/jpeg',
    JPH              = 'image/jph',
    JPM              = 'image/jpm',
    JPS              = 'image/x-jps',
    JPX              = 'image/jpx',
    JSON             = 'application/json',
    JUMBF            = 'application/octet-stream', -- #PH (invented format)
    JXL              = 'image/jxl', -- #PH (NC)
    JXR              = 'image/jxr',
    K25              = 'image/x-kodak-k25',
    KDC              = 'image/x-kodak-kdc',
    KEY              = 'application/x-iwork-keynote-sffkey',
    LFP              = 'image/x-lytro-lfp', -- #PH (NC)
    LIF              = 'image/x-lif',
    LNK              = 'application/octet-stream',
    LRI              = 'image/x-light-lri',
    M2T              = 'video/mpeg',
    M2TS             = 'video/m2ts',
    MAX              = 'application/x-3ds',
    MEF              = 'image/x-mamiya-mef',
    MIE              = 'application/x-mie',
    MIFF             = 'application/x-magick-image',
    MKA              = 'audio/x-matroska',
    MKS              = 'application/x-matroska',
    MKV              = 'video/x-matroska',
    MNG              = 'video/mng',
    MOBI             = 'application/x-mobipocket-ebook',
    MOI              = 'application/octet-stream', -- #PH (NC)
    MOS              = 'image/x-raw',
    MOV              = 'video/quicktime',
    MP3              = 'audio/mpeg',
    MP4              = 'video/mp4',
    MPC              = 'audio/x-musepack',
    MPEG             = 'video/mpeg',
    MRC              = 'image/x-mrc',
    MRW              = 'image/x-minolta-mrw',
    MXF              = 'application/mxf',
    NEF              = 'image/x-nikon-nef',
    NKSC             = 'application/x-nikon-nxstudio',
    NRW              = 'image/x-nikon-nrw',
    NUMBERS          = 'application/x-iwork-numbers-sffnumbers',
    ODB              = 'application/vnd.oasis.opendocument.database',
    ODC              = 'application/vnd.oasis.opendocument.chart',
    ODF              = 'application/vnd.oasis.opendocument.formula',
    ODG              = 'application/vnd.oasis.opendocument.graphics',
    ODI              = 'application/vnd.oasis.opendocument.image',
    ODP              = 'application/vnd.oasis.opendocument.presentation',
    ODS              = 'application/vnd.oasis.opendocument.spreadsheet',
    ODT              = 'application/vnd.oasis.opendocument.text',
    OGG              = 'audio/ogg',
    OGV              = 'video/ogg',
    ONP              = 'application/on1',
    ORF              = 'image/x-olympus-orf',
    OTF              = 'application/font-otf',
    PAGES            = 'application/x-iwork-pages-sffpages',
    PBM              = 'image/x-portable-bitmap',
    PCAP             = 'application/vnd.tcpdump.pcap',
    PCD              = 'image/x-photo-cd',
    PCX              = 'image/pcx',
    PDB              = 'application/vnd.palm',
    PDF              = 'application/pdf',
    PEF              = 'image/x-pentax-pef',
    PFA              = 'application/x-font-type1', -- # (needed if handled by PostScript module)
    PGF              = 'image/pgf',
    PGM              = 'image/x-portable-graymap',
    PHP              = 'application/x-httpd-php',
    PICT             = 'image/pict',
    PLIST            = 'application/xml', -- # (binary PLIST format is 'application/x-plist', recognized at run time)
    PMP              = 'image/x-sony-pmp', -- #PH (NC)
    PNG              = 'image/png',
    POT              = 'application/vnd.ms-powerpoint',
    POTM             = 'application/vnd.ms-powerpoint.template.macroEnabled.12',
    POTX             = 'application/vnd.openxmlformats-officedocument.presentationml.template',
    PPAM             = 'application/vnd.ms-powerpoint.addin.macroEnabled.12',
    PPAX             = 'application/vnd.openxmlformats-officedocument.presentationml.addin', -- # (NC, PH invented)
    PPM              = 'image/x-portable-pixmap',
    PPS              = 'application/vnd.ms-powerpoint',
    PPSM             = 'application/vnd.ms-powerpoint.slideshow.macroEnabled.12',
    PPSX             = 'application/vnd.openxmlformats-officedocument.presentationml.slideshow',
    PPT              = 'application/vnd.ms-powerpoint',
    PPTM             = 'application/vnd.ms-powerpoint.presentation.macroEnabled.12',
    PPTX             = 'application/vnd.openxmlformats-officedocument.presentationml.presentation',
    PS               = 'application/postscript',
    PSD              = 'application/vnd.adobe.photoshop',
    PSP              = 'image/x-paintshoppro', -- #(NC)
    QTIF             = 'image/x-quicktime',
    R3D              = 'video/x-red-r3d', -- #PH (invented)
    RA               = 'audio/x-pn-realaudio',
    RAF              = 'image/x-fujifilm-raf',
    RAM              = 'audio/x-pn-realaudio',
    RAR              = 'application/x-rar-compressed',
    RAW              = 'image/x-raw',
    RM               = 'application/vnd.rn-realmedia',
    RMVB             = 'application/vnd.rn-realmedia-vbr',
    RPM              = 'audio/x-pn-realaudio-plugin',
    RSRC             = 'application/ResEdit',
    RTF              = 'text/rtf',
    RV               = 'video/vnd.rn-realvideo',
    RW2              = 'image/x-panasonic-rw2',
    RWL              = 'image/x-leica-rwl',
    RWZ              = 'image/x-rawzor', -- #(duplicated in Rawzor.pm)
    SEQ              = 'image/x-flir-seq', -- #PH (NC)
    SKETCH           = 'application/sketch',
    SR2              = 'image/x-sony-sr2',
    SRF              = 'image/x-sony-srf',
    SRW              = 'image/x-samsung-srw',
    SVG              = 'image/svg+xml',
    SWF              = 'application/x-shockwave-flash',
    TAR              = 'application/x-tar',
    THMX             = 'application/vnd.ms-officetheme',
    TIFF             = 'image/tiff',
    TNEF             = 'application/vnd.ms-tnef',
    Torrent          = 'application/x-bittorrent',
    TTC              = 'application/font-ttf',
    TTF              = 'application/font-ttf',
    TXT              = 'text/plain',
    VCard            = 'text/vcard',
    VRD              = 'application/octet-stream', -- #PH (NC)
    VSD              = 'application/x-visio',
    VSDX             = 'application/vnd.ms-visio.drawing',
    WDP              = 'image/vnd.ms-photo',
    WEBM             = 'video/webm',
    WMA              = 'audio/x-ms-wma',
    WMF              = 'application/x-wmf',
    WMV              = 'video/x-ms-wmv',
    WPG              = 'image/x-wpg',
    WTV              = 'video/x-ms-wtv',
    WV               = 'audio/x-wavpack',
    X3F              = 'image/x-sigma-x3f',
    XCF              = 'image/x-xcf',
    XISF             = 'image/x-xisf',
    XLA              = 'application/vnd.ms-excel',
    XLAM             = 'application/vnd.ms-excel.addin.macroEnabled.12',
    XLS              = 'application/vnd.ms-excel',
    XLSB             = 'application/vnd.ms-excel.sheet.binary.macroEnabled.12',
    XLSM             = 'application/vnd.ms-excel.sheet.macroEnabled.12',
    XLSX             = 'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet',
    XLT              = 'application/vnd.ms-excel',
    XLTM             = 'application/vnd.ms-excel.template.macroEnabled.12',
    XLTX             = 'application/vnd.openxmlformats-officedocument.spreadsheetml.template',
    XML              = 'application/xml',
    XMP              = 'application/rdf+xml',
    ZIP              = 'application/zip',
}

-- (upstream's %Image::ExifTool::mimeType is a package variable that other
--  modules read -- OOXML.pm builds its MIME-to-file-type reverse lookup from
--  it -- so it is exported here under the same name)
ExifTool.mimeType = mimeType

-- module names for processing routines of each file type
-- - undefined entries default to same module name as file type
-- - module name '' defaults to Image::ExifTool
-- - module name '0' indicates a recognized but unsupported file
-- (upstream %moduleName -- a 0 value marks the latter, which is what
--  GetFileType's "supported" filter keys off; an empty string means the
--  type is handled in this file)
moduleName = {
    AA          = 'Audible',
    ALIAS       = 0,
    AVC         = 0,
    BTF         = 'BigTIFF',
    BZ2         = 0,
    CRW         = 'CanonRaw',
    CHM         = 'EXE',
    COS         = 'CaptureOne',
    CZI         = 'ZISRAW',
    DEX         = 0,
    DOCX        = 'OOXML',
    DCX         = 0,
    DIR         = 0,
    DR4         = 'CanonVRD',
    DSS         = 'Olympus',
    DWF         = 0,
    DWG         = 0,
    DXF         = 0,
    EPS         = 'PostScript',
    EXIF        = '',
    EXR         = 'OpenEXR',
    EXV         = '',
    ICC         = 'ICC_Profile',
    IND         = 'InDesign',
    FIT         = 'Garmin',
    FLV         = 'Flash',
    FPF         = 'FLIR',
    FPX         = 'FlashPix',
    GZIP        = 'ZIP',
    HDR         = 'Radiance',
    JP2         = 'Jpeg2000',
    JPEG        = '',
    JUMBF       = 'Jpeg2000',
    KVAR        = 'Kandao',
    LFP         = 'Lytro',
    LRI         = 0,
    MOV         = 'QuickTime',
    MKV         = 'Matroska',
    MP3         = 'ID3',
    MRW         = 'MinoltaRaw',
    NKA         = 'Nikon',
    OGG         = 'Ogg',
    ORF         = 'Olympus',
    PDB         = 'Palm',
    PCD         = 'PhotoCD',
    PFM2        = 'Other',
    PHP         = 0,
    PMP         = 'Sony',
    PS          = 'PostScript',
    PSD         = 'Photoshop',
    QTIF        = 'QuickTime',
    R3D         = 'Red',
    RAF         = 'FujiFilm',
    RAR         = 'ZIP',
    RAW         = 'KyoceraRaw',
    RWZ         = 'Rawzor',
    SWF         = 'Flash',
    TAR         = 0,
    TIFF        = '',
    TXT         = 'Text',
    VRD         = 'CanonVRD',
    WMF         = 0,
    WV          = 'WavPack',
    X3F         = 'SigmaRaw',
    XCF         = 'GIMP',
}

ExifTool.testLen = 1024    -- number of bytes to read when testing for magic number

-- quick "magic number" file test used to avoid loading module unnecessarily:
-- - regular expression evaluated on first $testLen bytes of file
-- - must match beginning at first byte in file
-- - this test must not be more stringent than module logic
-- (the patterns are carried over verbatim from upstream, so they are PCRE2,
--  not Lua patterns, and are matched through the perl facade; long-bracket
--  strings keep the backslashes readable exactly as in the Perl source)
magicNumber = {
    AA   = [==[.{4}\x57\x90\x75\x36]==],
    AAC  = [==[\xff[\xf0\xf1]]==],
    AIFF = [==[(FORM....AIF[FC]|AT&TFORM)]==],
    ALIAS= [==[book\0\0\0\0mark\0\0\0\0]==],
    APE  = [==[(MAC |APETAGEX|ID3)]==],
    ASF  = [==[\x30\x26\xb2\x75\x8e\x66\xcf\x11\xa6\xd9\x00\xaa\x00\x62\xce\x6c]==],
    AVC  = [==[\+A\+V\+C\+]==],
    Torrent = [==[d\d+:\w+]==],
    BMP  = [==[BM]==],
    BPG  = [==[BPG\xfb]==],
    BTF  = [==[(II\x2b\0|MM\0\x2b)]==],
    BZ2  = [==[BZh[1-9]\x31\x41\x59\x26\x53\x59]==],
    CHM  = [==[ITSF.{20}\x10\xfd\x01\x7c\xaa\x7b\xd0\x11\x9e\x0c\0\xa0\xc9\x22\xe6\xec]==],
    CRW  = [==[(II|MM).{4}HEAP(CCDR|JPGM)]==],
    CZI  = [==[ZISRAWFILE\0{6}]==],
    DCX  = [==[\xb1\x68\xde\x3a]==],
    DEX  = [==[dex\n035\0]==],
    DICOM= [==[(.{128}DICM|\0[\x02\x04\x06\x08]\0[\0-\x20]|[\x02\x04\x06\x08]\0[\0-\x20]\0)]==],
    DOCX = [==[PK\x03\x04]==],
    DPX  = [==[(SDPX|XPDS)]==],
    DR4  = [==[IIII[\x04|\x05]\0\x04\0]==],
    DSF  = [==[DSD \x1c\0{7}.{16}fmt ]==],
    DSS  = [==[(\x02dss|\x03ds2)]==],
    DV   = [==[\x1f\x07\0[\x3f\xbf]]==], -- (not tested if extension recognized)
    DWF  = [==[\(DWF V\d]==],
    DWG  = [==[AC10\d{2}\0]==],
    DXF  = [==[\s*0\s+\0?\s*SECTION\s+2\s+HEADER]==],
    EPS  = [==[(%!PS|%!Ad|\xc5\xd0\xd3\xc6)]==],
    EXE  = [==[(MZ|\xca\xfe\xba\xbe|\xfe\xed\xfa[\xce\xcf]|[\xce\xcf]\xfa\xed\xfe|Joy!peff|\x7fELF|#!\s*/\S*bin/|!<arch>\x0a)]==],
    EXIF = [==[(II\x2a\0|MM\0\x2a)]==],
    EXR  = [==[\x76\x2f\x31\x01]==],
    EXV  = [==[\xff\x01Exiv2]==],
    FIT  = [==[.{8}\.FIT]==],
    FITS = [==[SIMPLE  = {20}T]==],
    FLAC = [==[(fLaC|ID3)]==],
    FLIF = [==[FLIF[0-\x6f][0-2]]==],
    FLIR = [==[[AF]FF\0]==],
    FLV  = [==[FLV\x01]==],
    Font = [==[((\0\x01\0\0|OTTO|true|typ1)[\0\x01]|ttcf\0[\x01\x02]\0\0|\0[\x01\x02]|]==] ..
           [==[(.{6})?%!(PS-(AdobeFont-|Bitstream )|FontType1-)|Start(Comp|Master)?FontMetrics|wOF[F2])]==],
    FPF  = [==[FPF Public Image Format\0]==],
    FPX  = [==[\xd0\xcf\x11\xe0\xa1\xb1\x1a\xe1]==],
    GIF  = [==[GIF8[79]a]==],
    GZIP = [==[\x1f\x8b\x08]==],
    HDR  = [==[#\?(RADIANCE|RGBE)\x0a]==],
    HTML = [==[(\xef\xbb\xbf)?\s*(?i)<(!DOCTYPE\s+HTML|HTML|\?xml)]==], -- (case insensitive)
    ICC  = [==[.{12}(scnr|mntr|prtr|link|spac|abst|nmcl|nkpf|cenc|mid |mlnk|mvis)]==] ..
           [==[(XYZ |Lab |Luv |YCbr|Yxy |RGB |GRAY|HSV |HLS |CMYK|CMY |[2-9A-F]CLR|nc..|\0{4}){2}]==],
    ICO  = [==[\0\0[\x01\x02]\0[^0]\0]==], -- (reasonably assume that the file contains less than 256 images)
    IND  = [==[\x06\x06\xed\xf5\xd8\x1d\x46\xe5\xbd\x31\xef\xe7\xfe\x74\xb7\x1d]==],
  -- ISO  =  signature is at byte 32768
    ITC  = [==[.{4}itch]==],
    JP2  = [==[(\0\0\0\x0cjP(  |\x1a\x1a)\x0d\x0a\x87\x0a|\xff\x4f\xff\x51\0)]==],
    JPEG = [==[\xff\xd8\xff]==],
    JSON = [==[(\xef\xbb\xbf)?\s*(\[\s*)?\{\s*"[^"]*"\s*:]==],
    JUMBF= [==[.{4}jumb\0.{3}jumd]==],
    JXL  = [==[(\xff\x0a|\0\0\0\x0cJXL \x0d\x0a......ftypjxl )]==],
    KVAR = [==[.{2}\0\0[A-Z].{31}(CHAR|BOOL|[US](8|16|32|64)|FLOAT|DOUBLE)\0]==],
    LFP  = [==[\x89LFP\x0d\x0a\x1a\x0a]==],
    LIF  = [==[\x70\0{3}.{4}\x2a.{4}<\0]==],
    LNK  = [==[(.{4}\x01\x14\x02\0{5}\xc0\0{6}\x46|\[[InternetShortcut\][\x0d\x0a])]==],
    LRI  = [==[LELR \0]==],
    M2TS = [==[.{0,191}?\x47(.{187}|.{191})\x47(.{187}|.{191})\x47]==],
    MacOS= [==[\0\x05\x16\x07\0.\0\0Mac OS X        ]==],
    MIE  = [==[~[\x10\x18]\x04.0MIE]==],
    MIFF = [==[id=ImageMagick]==],
    MKV  = [==[\x1a\x45\xdf\xa3]==],
    MOV  = [==[.{4}(free|skip|wide|ftyp|pnot|PICT|pict|moov|mdat|junk|uuid)]==], -- (duplicated in WriteQuickTime.pl !!)
  -- MP3  =  difficult to rule out
    MPC  = [==[(MP\+|ID3)]==],
    MOI  = [==[V6]==],
    MPEG = [==[\0\0\x01[\xb0-\xbf]]==],
    MRC  = [==[.{64}[\x01\x02\x03]\0\0\0[\x01\x02\x03]\0\0\0[\x01\x02\x03]\0\0\0.{132}MAP[\0 ](\x44\x44|\x44\x41|\x11\x11)\0\0]==],
    MRW  = [==[\0MR[MI]]==],
    MXF  = [==[\x06\x0e\x2b\x34\x02\x05\x01\x01\x0d\x01\x02]==], -- (not tested if extension recognized)
    NKA  = [==[NIKONADJ]==],
    OGG  = [==[(OggS|ID3)]==],
    ORF  = [==[(II|MM)]==],
    PCAP = [==[\xa1\xb2(\xc3\xd4|\x3c\x4d)\0.\0.|(\xd4\xc3|\x4d\x3c)\xb2\xa1.\0.\0|\x0a\x0d\x0d\x0a.{4}(\x1a\x2b\x3c\x4d|\x4d\x3c\x2b\x1a)|GMBU\0\x02]==],
  -- PCD  =  signature is at byte 2048
    PCX  = [==[\x0a[\0-\x05]\x01[\x01\x02\x04\x08].{64}[\0-\x02]]==],
    PDB  = [==[.{60}(\.pdfADBE|TEXtREAd|BVokBDIC|DB99DBOS|PNRdPPrs|DataPPrs|vIMGView|]==] ..
           [==[PmDBPmDB|InfoINDB|ToGoToGo|SDocSilX|JbDbJBas|JfDbJFil|DATALSdb|Mdb1Mdb1|]==] ..
           [==[BOOKMOBI|DataPlkr|DataSprd|SM01SMem|TEXtTlDc|InfoTlIf|DataTlMl|DataTlPt|]==] ..
           [==[dataTDBP|TdatTide|ToRaTRPW|zTXTGPlm|BDOCWrdS)]==],
    PDF  = [==[\s*%PDF-\d+\.\d+]==],
    PFM  = [==[P[Ff]\x0a\d+ \d+\x0a[-+0-9.]+\x0a]==],
    PGF  = [==[PGF]==],
    PHP  = [==[<\?php\s]==],
    PICT = [==[(.{10}|.{522})(\x11\x01|\x00\x11)]==],
    PLIST= [==[(bplist0|\s*<|\xfe\xff\x00)]==],
    PMP  = [==[.{8}\0{3}\x7c.{112}\xff\xd8\xff\xdb]==],
    PNG  = [==[(\x89P|\x8aM|\x8bJ)NG\r\n\x1a\n]==],
    PPM  = [==[P[1-6]\s+]==],
    PS   = [==[(%!PS|%!Ad|\xc5\xd0\xd3\xc6)]==],
    PSD  = [==[8BPS\0[\x01\x02]]==],
    PSP  = [==[Paint Shop Pro Image File\x0a\x1a\0{5}]==],
    QTIF = [==[.{4}(idsc|idat|iicc)]==],
    R3D  = [==[\0\0..RED(1|2)]==],
    RAF  = [==[FUJIFILM]==],
    RAR  = [==[Rar!\x1a\x07\x01?\0]==],
    RAW  = [==[(.{25}ARECOYK|II|MM)]==],
    Real = [==[(\.RMF|\.ra\xfd|pnm://|rtsp://|http://)]==],
    RIFF = [==[(RIFF|LA0[234]|OFR |LPAC|wvpk|RF64)]==], -- RIFF plus other variants
    RSRC = [==[(....)?\0\0\x01\0]==],
    RTF  = [==[[\n\r]*\{[\n\r]*\\rtf]==],
    RWZ  = [==[rawzor]==],
    SWF  = [==[[FC]WS[^\0]]==],
    TAR  = [==[.{257}ustar(  )?\0]==], -- (this doesn't catch old-style tar files)
    TNEF = [==[\x78\x9f\x3e\x22..\x01\x06\x90\x08\0]==],
    TXT  = [==[(\xff\xfe|(\0\0)?\xfe\xff|(\xef\xbb\xbf)?[\x07-\x0d\x20-\x7e\x80-\xfe]*$)]==],
    TIFF = [==[(II|MM)]==], -- don't test magic number (some raw formats are different)
    VCard= [==[(?i)BEGIN:(VCARD|VCALENDAR|VNOTE)\r\n]==],
    VRD  = [==[CANON OPTIONAL DATA\0]==],
    WMF  = [==[(\xd7\xcd\xc6\x9a\0\0|\x01\0\x09\0\0\x03)]==],
    WPG  = [==[\xff\x57\x50\x43]==],
    WTV  = [==[\xb7\xd8\x00\x20\x37\x49\xda\x11\xa6\x4e\x00\x07\xe9\x5e\xad\x8d]==],
    X3F  = [==[FOVb]==],
    XCF  = [==[gimp xcf ]==],
    XISF = [==[XISF0100]==],
    XMP  = [==[\0{0,3}(\xfe\xff|\xff\xfe|\xef\xbb\xbf)?\0{0,3}\s*<]==],
    ZIP  = [==[PK\x03\x04]==],
}
-- (published like upstream's package variable %magicNumber, see above)
ExifTool.magicNumber = magicNumber

-- file types with weak magic number recognition
weakMagic = { MP3 = 1 }

-- file types that are determined by the process proc when FastScan > 2
-- (when done, the process proc must exit after SetFileType if FastScan is > 2)
processType = {}
for _, t in ipairs({ 'JPEG', 'TIFF', 'XMP', 'AIFF', 'EXE', 'Font', 'PS', 'Real', 'VCard', 'TXT' }) do processType[t] = 1 end

-- Compact/XMPShorthand option settings
compactOpt = {
    nopadding = 'NoPadding', noindent = 'NoIndent', nonewline = 'NoNewline',
    shorthand = 'Shorthand', onedesc = 'OneDesc',
    all = { 'NoPadding','NoIndent','NoNewline','Shorthand','OneDesc' },
    allspace = { 'NoPadding','NoIndent','NoNewline' }, allformat = { 'Shorthand','OneDesc' },
    -- aliases to cover anticipated user typos
    nonewlines = 'NoNewline', nospace = 'NoIndent', nospaces = 'NoIndent',
    nopad = 'NoPadding', onedescr = 'OneDesc',
    -- allow numerical settings for backward compatibility
    ['0'] = 'None',
    ['1'] = 'NoPadding',
    ['2'] = { 'NoPadding','NoIndent' },
    ['3'] = { 'NoPadding','NoIndent','OneDesc' },
    ['4'] = { 'NoPadding','NoIndent','OneDesc','NoNewline' },
    ['5'] = { 'NoPadding','NoIndent','OneDesc','NoNewline','Shorthand' },
}
xmpShorthandOpt = { ['0'] = 'None', ['1'] = 'Shorthand', ['2'] = { 'Shorthand','OneDesc' } }

-- lookup for valid character set names (keys are all lower case)
-- (ExifTool.pm:1077; upstream %charsetName is a package variable read by
--  FlashPix.pm, Palm.pm, RTF.pm and TNEF.pm, so publish it the same way)
charsetName = {
    --   Charset setting                       alias(es)
    -- -------------------------   --------------------------------------------
    utf8        = 'UTF8',        cp65001 = 'UTF8', ['utf-8'] = 'UTF8',
    latin       = 'Latin',       cp1252  = 'Latin', latin1 = 'Latin',
    latin2      = 'Latin2',      cp1250  = 'Latin2',
    cyrillic    = 'Cyrillic',    cp1251  = 'Cyrillic', russian = 'Cyrillic',
    greek       = 'Greek',       cp1253  = 'Greek',
    turkish     = 'Turkish',     cp1254  = 'Turkish',
    hebrew      = 'Hebrew',      cp1255  = 'Hebrew',
    arabic      = 'Arabic',      cp1256  = 'Arabic',
    baltic      = 'Baltic',      cp1257  = 'Baltic',
    vietnam     = 'Vietnam',     cp1258  = 'Vietnam',
    thai        = 'Thai',        cp874   = 'Thai',
    doslatinus  = 'DOSLatinUS',  cp437   = 'DOSLatinUS',
    doslatin1   = 'DOSLatin1',   cp850   = 'DOSLatin1',
    doscyrillic = 'DOSCyrillic', cp866   = 'DOSCyrillic',
    macroman    = 'MacRoman',    cp10000 = 'MacRoman', mac = 'MacRoman', roman = 'MacRoman',
    maclatin2   = 'MacLatin2',   cp10029 = 'MacLatin2',
    maccyrillic = 'MacCyrillic', cp10007 = 'MacCyrillic',
    macgreek    = 'MacGreek',    cp10006 = 'MacGreek',
    macturkish  = 'MacTurkish',  cp10081 = 'MacTurkish',
    macromanian = 'MacRomanian', cp10010 = 'MacRomanian',
    maciceland  = 'MacIceland',  cp10079 = 'MacIceland',
    maccroatian = 'MacCroatian', cp10082 = 'MacCroatian',
}
ExifTool.charsetName = charsetName

-- list of main tag tables to load in LoadAllTables() (sub-tables are recursed
-- automatically).  Note: They will appear in this order in the documentation
-- unless tweaked in BuildTagLookup::GetTableOrder().
-- (the entries are upstream's own, with '::' spelled '.' -- the port's table
--  names are 'lexiftool.BMP.OS2' where upstream has 'Image::ExifTool::BMP::OS2')
loadAllTables = {
    'PhotoMechanic', 'Exif', 'GeoTiff', 'CanonRaw', 'KyoceraRaw', 'Lytro', 'MinoltaRaw', 'PanasonicRaw',
    'SigmaRaw', 'JPEG', 'GIMP', 'Jpeg2000', 'GIF', 'BMP', 'BMP.OS2', 'BMP.Extra', 'BPG', 'BPG.Extensions',
    'WPG', 'ICO', 'PICT', 'PNG', 'MNG', 'FLIF', 'DjVu', 'DPX', 'OpenEXR', 'ZISRAW', 'MRC', 'LIF', 'MRC.FEI12', 'MIFF',
    'PCX', 'PGF', 'PSP', 'PhotoCD', 'Radiance', 'Other.PFM', 'PDF', 'PostScript', 'Photoshop.Header',
    'Photoshop.Layers', 'Photoshop.ImageData', 'FujiFilm.RAFHeader', 'FujiFilm.RAF',
    'FujiFilm.IFD', 'FujiFilm.MRAW', 'Samsung.Trailer', 'Sony.SRF2', 'Sony.SR2SubIFD',
    'Sony.PMP', 'ITC', 'ID3', 'ID3.Lyrics3', 'FLAC', 'AAC', 'Ogg', 'Vorbis', 'DSF', 'WavPack', 'APE',
    'APE.NewHeader', 'APE.OldHeader', 'Audible', 'MPC', 'MPEG.Audio', 'MPEG.Video', 'MPEG.Xing',
    -- ('QuickTime.Stream' upstream: QuickTimeStream.pl is a separate FILE but
    --  the same PACKAGE there, while this port makes it a separate module --
    --  so the head is named for the module that actually holds it.
    --  'QuickTime.ImageFile' lives in QuickTime.lua, as upstream)
    'M2TS', 'QuickTime', 'QuickTime.ImageFile', 'QuickTimeStream.Stream', 'QuickTimeStream.Tags360Fly',
    'Matroska', 'Matroska.StdTag', 'MOI', 'MXF', 'DV', 'Flash', 'Flash.FLV', 'Real.Media',
    'Real.Audio', 'Real.Metafile', 'Red', 'RIFF', 'AIFF', 'ASF', 'TNEF', 'WTV', 'DICOM', 'Garmin.FIT',
    'FITS', 'XISF', 'MIE', 'JSON', 'HTML', 'XMP.SVG', 'Palm', 'Palm.MOBI', 'Palm.EXTH', 'Torrent', 'EXE',
    'EXE.PEVersion', 'EXE.PEString', 'EXE.DebugRSDS', 'EXE.DebugNB10', 'EXE.Misc',
    'EXE.MachO', 'EXE.PEF', 'EXE.ELF', 'EXE.UAPI8', 'EXE.AR', 'EXE.CHM', 'LNK', 'LNK.INI', 'PCAP',
    'Font', 'VCard', 'Text', 'VCard.VCalendar', 'VCard.VNote', 'RSRC', 'Rawzor', 'ZIP', 'ZIP.GZIP', 'ZIP.RAR',
    'ZIP.RAR5', 'RTF', 'OOXML', 'iWork', 'ISO', 'FLIR.AFF', 'FLIR.FPF', 'MacOS', 'MacOS.MDItem',
    'FlashPix.DocTable',
}
-- (upstream @loadAllTables is a package variable read by Writer.pl's
--  LoadAllTables, so publish it here the same way)
ExifTool.loadAllTables = loadAllTables

-- alphabetical list of current Lang modules
-- (upstream @langs/$defaultLang are package variables read by
--  TagInfoXML.pm's LoadLangModules and Write, so publish them the same way.
--  The list is upstream's -- it names the Lang modules that exist upstream,
--  not the ones this port has ported; LoadLangModules warns about the rest,
--  exactly as upstream would with a missing module)
ExifTool.langs = { 'cs', 'de', 'en', 'en_ca', 'en_gb', 'es', 'fi', 'fr', 'it', 'ja', 'ko', 'nl', 'pl', 'ru', 'sk', 'sv', 'tr', 'zh_cn', 'zh_tw' }

ExifTool.defaultLang = 'en'    -- default language

-- list of available options
-- +-----------------------------------------------------+
-- ! DON'T FORGET!!  When adding any new option, must    !
-- ! decide how it is handled in SetNewValuesFromFile()  !
-- +-----------------------------------------------------+
-- (Note: All options must exist in this lookup, even if undefined,
-- to facilitate case-insensitive options. 'Group#' is handled specially)
-- (item 3 is a flag indicating the option is undocumented)
availableOptions = {
    { 'Binary',           nil,    'flag to extract binary values even if tag not specified' },
    { 'ByteOrder',        nil,    'default byte order when creating EXIF information' },
    { 'ByteUnit',         'SI',   'units for byte conversions (SI or Binary)' },
    { 'Charset',          'UTF8', 'character set for converting Unicode characters' },
    { 'CharsetEXIF',      nil,    'internal EXIF "ASCII" string encoding' },
    { 'CharsetFileName',  nil,    'external encoding for file names' },
    { 'CharsetID3',       'Latin','internal ID3v1 character set' },
    { 'CharsetIPTC',      'Latin','fallback IPTC character set if no CodedCharacterSet' },
    { 'CharsetPhotoshop', 'Latin','internal encoding for Photoshop resource names' },
    { 'CharsetQuickTime', 'MacRoman', 'internal QuickTime string encoding' },
    { 'CharsetRIFF',      0,      'internal RIFF string encoding (0=default to Latin)' },
    { 'Compact',          { },    'write compact XMP' },
    { 'Composite',        1,      'flag to calculate Composite tags' },
    { 'Compress',         nil,    'flag to write new values as compressed if possible' },
    { 'CoordFormat',      nil,    'GPS lat/long coordinate format' },
    { 'DateFormat',       nil,    'format for date/time' },
    { 'Debug',            nil,    'enable debugging output', 1 }, -- (undocumented)
    { 'Duplicates',       1,      'flag to save duplicate tag values' },
    -- ("require Encode" hangs on my Windows 10 virtual machine running under MacOS if
    --  the current working directory has a long path name.  This problem hasn't been
    --  seen on other Windows systems, so I'm leaving this option undocumented for now)
    { 'EncodeHangs',      nil,    'flag set to avoid using Encode if it hangs on your system', 1 }, -- (undocumented)
    { 'Escape',           nil,    'escape special characters' },
    { 'Exclude',          nil,    'tags to exclude' },
    { 'ExtendedXMP',      1,      'strategy for reading extended XMP' },
    { 'ExtractEmbedded',  nil,    'flag to extract information from embedded documents' },
    { 'FastScan',         nil,    'flag to avoid scanning for trailer' },
    { 'Filter',           nil,    'output filter for all tag values' },
    { 'FilterW',          nil,    'input filter when writing tag values' },
    { 'FixBase',          nil,    'fix maker notes base offsets' },
    { 'Geolocation',      nil,    'generate geolocation tags' },
    { 'GeolocAltNames',   1,      'search alternate city names if available' },
    { 'GeolocFeature',    nil,    'regular expression of geolocation features to match' },
    { 'GeolocMinPop',     nil,    'minimum geolocation population' },
    { 'GeolocMaxDist',    nil,    'maximum geolocation distance' },
    { 'GeoMaxIntSecs',    1800,   'geotag maximum interpolation time (secs)' },
    { 'GeoMaxExtSecs',    1800,   'geotag maximum extrapolation time (secs)' },
    { 'GeoMaxHDOP',       nil,    'geotag maximum HDOP' },
    { 'GeoMaxPDOP',       nil,    'geotag maximum PDOP' },
    { 'GeoMinSats',       nil,    'geotag minimum satellites' },
    { 'GeoHPosErr',       nil,    'geotag GPSHPositioningError based on $GPSDOP' },
    { 'GeoSpeedRef',      nil,    'geotag GPSSpeedRef' },
    { 'GeoUserTag',       nil,    'user-defined tags for geotagging' },
    { 'GlobalTimeShift',  nil,    'apply time shift to all extracted date/time values' },
    { 'GPSQuadrant',      nil,    'quadrant for GPS if not otherwise known' },
    { 'Group#',           nil,    'return tags for specified groups in family #' },
    { 'HexTagIDs',        0,      'use hex tag ID\'s in family 7 group names' },
    { 'HtmlDump',         0,      'HTML dump (0-3, higher # = bigger limit)' },
    { 'HtmlDumpBase',     nil,    'base address for HTML dump' },
    { 'IgnoreGroups',     nil,    'list of groups to ignore when extracting' },
    { 'IgnoreMinorErrors',nil,    'ignore minor errors when reading/writing' },
    { 'IgnoreTags',       nil,    'list of tags to ignore when extracting' },
    { 'ImageHashType',    'MD5',  'image hash algorithm' },
    { 'KeepUTCTime',      nil,    'do not convert times stored as UTC' },
    { 'Lang',       ExifTool.defaultLang, 'localized language for descriptions etc' },
    { 'LargeFileSupport', 1,      'flag indicating support of 64-bit file offsets' },
    { 'LimitLongValues',  60,     'length limit for long values' },
    { 'List',             nil,    '[deprecated, use ListSplit and ListJoin instead]', 1 },
    { 'ListItem',         nil,    'used to return a specific item from lists' },
    { 'ListJoin',         ', ',   'join lists together with this separator' },
    { 'ListSep',          ', ',   '[deprecated, use ListSplit and ListJoin instead]', 1 },
    { 'ListSplit',        nil,    'regex for splitting list-type tag values when writing' },
    --  LigoGPSScale - undocumented scale for unfuzzing LIGO GPS: 1,2,3 for standard scales (1 default), or scale value
    { 'MakerNotes',       nil,    'extract maker notes as a block' },
    { 'MDItemTags',       nil,    'extract MacOS metadata item tags' },
    { 'MissingTagValue',  nil,    'value for missing tags when expanded in expressions' },
    { 'NoMandatory',      nil,    'bypass writing of mandatory EXIF tags' },
    { 'NoMultiExif',      nil,    'raise error when writing multi-segment EXIF' },
    { 'NoPDFList',        nil,    'flag to avoid splitting PDF List-type tag values' },
    { 'NoWarning',        nil,    'regular expression for warnings to suppress' },
    { 'Password',         nil,    'password for password-protected PDF documents' },
    { 'Plot',             nil,    'SVG plot settings' },
    { 'PrintCSV',         nil,    'flag to print CSV directly (selected metadata types only)' },
    { 'PrintConv',        1,      'flag to enable print conversion' },
    { 'QuickTimeHandler', 1,      'flag to add mdir Handler to newly created Meta box' },
    { 'QuickTimePad',     nil,    'flag to preserve padding of QuickTime CR3 tags' },
    { 'QuickTimeUndLang', nil,    'use 0x55c4 instead of 0x0000 for undefined language code' },
    { 'QuickTimeUTC',     nil,    'assume that QuickTime date/time tags are stored as UTC' },
    { 'RequestAll',       nil,    'extract all tags that must be specifically requested' },
    { 'RequestTags',      nil,    'extra tags to request (on top of those in the tag list)' },
    { 'SaveBin',          nil,    'save binary values of tags' },
    { 'SaveFormat',       nil,    'save family 6 tag TIFF format' },
    { 'SavePath',         nil,    'save family 5 location path' },
    { 'ScanForXMP',       nil,    'flag to scan for XMP information in all files' },
    { 'Sort',             'Input','order to sort found tags (Input, File, Tag, Descr, Group#)' },
    { 'Sort2',            'File', 'secondary sort order for tags in a group (File, Tag, Descr)' },
    { 'StrictDate',       nil,    'flag to return undef for invalid date conversions' },
    { 'StrictWrite',      nil,    'set to issue an error for "[error]" warnings' },
    { 'StrictXMP',        1,  'flag to avoid editing XMP in non-standard locations' },
    { 'Struct',           nil,    'return structures as hash references' },
    { 'StructFormat',     nil,    'format for structure serialization when reading/writing' },
    { 'SystemTags',       nil,    'extract additional File System tags' },
    { 'SystemTimeRes',    0,      'number of sub-second digits in system and epoch times' },
    { 'TextOut',        io.stdout, 'file for Verbose/HtmlDump output' },
    { 'TimeZone',         nil,    'local time zone' },
    { 'UndefTags',        nil,    'leave undef tags in -if conditions when -m or -f are used' },
    { 'Unknown',          0,      'flag to get values of unknown tags (0-2)' },
    { 'UserParam',        { },    'user parameters for additional user-defined tag values' },
    { 'Validate',         nil,    'perform additional validation' },
    { 'Verbose',          0,      'print verbose messages (0-5, higher # = more verbose)' },
    { 'WindowsLongPath',  0,      'enable support for long pathnames (enables WindowsWideFile)' },
    { 'WindowsWideFile',  nil,    'force the use of Windows wide-character file routines' }, -- (see forum15208)
    { 'WriteMode',        'wcg',  'enable all write modes by default' },
    { 'XAttrTags',        nil,    'extract MacOS extended attribute tags' },
    { 'XMPAutoConv',      1,      'automatic conversion of unknown XMP tag values' },
    { 'XMPShorthand',     0,      '[deprecated, use Compact=Shorthand instead]', 1 },
}

-- default family 0 group priority for writing
-- (NOTE: tags in groups not specified here will not be written unless
--  overridden by the module or specified when writing)
-- (upstream @defaultWriteGroups, ExifTool.pm:1221)
defaultWriteGroups = {
    'EXIF', 'IPTC', 'XMP', 'MakerNotes', 'QuickTime', 'Photoshop', 'ICC_Profile',
    'CanonVRD', 'Adobe',
}

-- group hash for ExifTool-generated tags
-- (allGroupsExifTool, used for the ExifTool-family pseudo-tags)
allGroupsExifTool = { [0]='ExifTool', [1]='ExifTool', [2]='ExifTool' }

-- (upstream %geoInfo, shared by all the Geolocation tags below)
geoInfoGroups = { [0]='ExifTool', [1]='ExifTool', [2]='Location' }

-- special tag names (not used for tag info)
-- (upstream %specialTags); used by the JSON module to avoid conflicts
-- between JSON tag names and table meta keys.  The entries are laid out
-- in the same 5-column grid as the upstream `qw(...)` block (left-aligned
-- columns, one entry per cell).
ExifTool.specialTags = {}
do
    local names = {
        'TABLE_NAME',      'SHORT_NAME',  'PROCESS_PROC', 'WRITE_PROC', 'CHECK_PROC',
        'GROUPS',          'FORMAT',      'FIRST_ENTRY',  'TAG_PREFIX', 'PRINT_CONV',
        'WRITABLE',        'TABLE_DESC',  'NOTES',        'IS_OFFSET',  'IS_SUBDIR',
        'EXTRACT_UNKNOWN', 'NAMESPACE',   'PREFERRED',    'SRC_TABLE',  'PRIORITY',
        'AVOID',           'WRITE_GROUP', 'LANG_INFO',    'VARS',       'DATAMEMBER',
        'SET_GROUP1',      'PERMANENT',   'INIT_TABLE',
    }
    for i = 1, #names do ExifTool.specialTags[names[i]] = 1 end
end
local specialTags = ExifTool.specialTags

function ExifTool.DummyWriteProc() return 1 end

-- (upstream @availableOptions, assigned with the other package lists below)

-- memory purge variables
local purgeFlag = 0
purgeTags = {}

-- (upstream %systemTagsNotes, spread into the System tags below; its one
--  entry is the Notes text)
local systemTagsNotes = [[
        extracted only if specifically requested or the API L<SystemTags|../ExifTool.html#SystemTags> or L<RequestAll|../ExifTool.html#RequestAll>
        option is set
    ]]

-- tag information for preview image -- this should be used for all
-- PreviewImage tags so they are handled properly when reading/writing
-- (upstream is the hash %Image::ExifTool::previewImageTagInfo, spread into
--  a tag entry first; conventions.md §2 turns a spread hash into a helper
--  that fills in the shared entries the tag entry does not set itself, as
--  the entry's own keys come after the spread and win)
previewImageTagInfo = {
    Name = 'PreviewImage',
    Writable = 'undef',
    -- a value of 'none' is ok...
    -- (Writer.pl:2995 evaluates WriteCheck with ($self, $tagInfo, $val))
    WriteCheck = function(self, _tagInfo, val) if val == 'none' then return nil end return self:CheckImage(val) end,
    DataTag = 'PreviewImage',
    -- accept either scalar or scalar reference
    RawConv = function(self, val, tag)
        -- (upstream hands ValidateImage a scalar reference and returns what it
        --  gives back -- also a reference, which is what makes the value print
        --  as "(Binary data N bytes)")
        val = self:ValidateImage(type(val) == 'table' and val.value or val, tag)
        if val == nil then return nil end
        return { ref = 'SCALAR', value = val }
    end,
    -- we allow preview image to be set to '', but we don't want a zero-length value
    -- in the IFD, so set it temporarily to 'none'.  Note that the length is <= 4,
    -- so this value will fit in the IFD so the preview fixup won't be generated.
    ValueConvInv = function(_self, val) if val == '' then val = 'none' end return val end,
}
function ExifTool.previewImageTagInfo(t)
    for k, v in pairs(previewImageTagInfo) do
        if t[k] == nil then t[k] = v end
    end
    return t
end

-- Extra tag table (mirror of the %Image::ExifTool::Extra subset used by the
-- File/ExifTool family pseudo-tags)
ExifTool.Extra = {
    GROUPS = { [0]='File', [1]='File', [2]='Image' },
    VARS = { ID_FMT = 'none' }, -- tag ID's aren't meaningful for these tags
    WRITE_PROC = ExifTool.DummyWriteProc,
    Error = {
        Priority = 0,
        Groups = allGroupsExifTool,
        Notes = [[
            returns errors that may have occurred while reading or writing a file.  Any
            Error will prevent the file from being processed.  Minor errors may be
            downgraded to warnings with the -m or L<IgnoreMinorErrors|../ExifTool.html#IgnoreMinorErrors> option
        ]],
    },
    Warning = {
        Priority = 0,
        Groups = allGroupsExifTool,
        Notes = [[
            returns warnings that may have occurred while reading or writing a file.
            Use the -a or L<Duplicates|../ExifTool.html#Duplicates> option to see all warnings if more than one
            occurred. Minor warnings may be ignored with the -m or L<IgnoreMinorErrors|../ExifTool.html#IgnoreMinorErrors>
            option.  Minor warnings with a capital "M" in the "[Minor]" designation
            indicate that the processing is affected by ignoring the warning.  Multiple
            identical warnings are indicated by a count after the warning message, eg.
            "[x2]" if the same warning occurred twice
        ]],
    },
    Comment = {
        Notes = 'comment embedded in JPEG, GIF89a or PPM/PGM/PBM image',
        Writable = 1,
        WriteGroup = 'Comment',
        Priority = 0, -- to preserve order of JPEG COM segments
    },
    Directory = {
        Groups = { [1]='System', [2]='Other' },
        Notes = [[
            the directory of the file as specified in the call to ExifTool, or "." if no
            directory was specified.  May be written to move the file to another
            directory that will be created if doesn't already exist
        ]],
        Writable = 1,
        WritePseudo = 1,
        Priority = 2,
        DelCheck = function() return "Can't delete" end,
        Protected = 1,
        RawConv = function(self, val) return self:ConvertFileName(val) end,
        -- translate backslashes in directory names and add trailing '/'
        ValueConvInv = function(self, val)
            val = self.InverseFileName(self, val)
            if not val:match('[^/]$') then return val end
            return val .. '/'
        end,
    },
    FileName = {
        Groups = { [1]='System', [2]='Other' },
        Writable = 1,
        WritePseudo = 1,
        DelCheck = function() return "Can't delete" end,
        Protected = 1,
        Priority = 2,
        Notes = [[
            may be written with a full path name to set FileName and Directory in one
            operation.  This is such a powerful feature that a TestName tag is provided
            to allow dry-run tests before actually writing the file name.  See
            L<filename.html|../filename.html> for more information on writing the
            FileName, Directory and TestName tags
        ]],
        RawConv = function(self, val) return self:ConvertFileName(val) end,
        ValueConvInv = function(self, val) return self.InverseFileName(self, val) end,
    },
    BaseName = {
        Groups = { [1]='System', [2]='Other' },
        Priority = 2,
        Notes = [[
            file name without extension. Not generated unless specifically requested or
            the API L<RequestAll|../ExifTool.html#RequestAll> option is set
        ]],
    },
    FilePath = {
        Groups = { [1]='System', [2]='Other' },
        Notes = [[
            absolute path of source file. Not generated unless specifically requested or
            the API L<RequestAll|../ExifTool.html#RequestAll> option is set.  Does not support Windows Unicode file
            names
        ]],
    },
    TestName = {
        Writable = 1,
        WritePseudo = 1,
        DelCheck = function() return "Can't delete" end,
        Protected = 1,
        WriteOnly = 1,
        Notes = [[
            this write-only tag may be used instead of FileName for dry-run tests of the
            file renaming feature.  Writing this tag prints the old and new file names
            to the console, but does not affect the file itself
        ]],
        ValueConvInv = function(self, val) return self.InverseFileName(self, val) end,
    },
    FileSequence = {
        Groups = { [0]='ExifTool', [1]='ExifTool', [2]='Other' },
        Notes = [[
            sequence number for each source file when extracting or copying information,
            including files that fail the -if condition of the command-line application,
            beginning at 0 for the first file.  Not generated unless specifically
            requested or the API L<RequestAll|../ExifTool.html#RequestAll> option is set
        ]],
    },
    FileSize = {
        Groups = { [1]='System', [2]='Other' },
        Notes = [[
            note that the print conversion for this tag uses SI prefixes by default:  1
            kB = 1000 bytes, etc.  Set the API ByteUnit option to "Binary" to use binary
            prefixes instead:  1 KiB = 1024 bytes, etc.
        ]],
        PrintConv = function(self, val) return ExifTool.ConvertFileSize(val, self) end,
    },
    ResourceForkSize = {
        Groups = { [1]='System', [2]='Other' },
        Notes = [[
            size of the file's resource fork if it contains data.  Mac OS only.  If this
            tag is generated the L<ExtractEmbedded|../ExifTool.html#ExtractEmbedded> option may be used to extract
            resource-fork information as a sub-document.  When writing, the resource
            fork is preserved by default, but it may be deleted with C<-rsrc:all=> on
            the command line
        ]],
        PrintConv = function(self, val) return ExifTool.ConvertFileSize(val, self) end,
    },
    ZoneIdentifier = {
        Groups = { [1] = 'System', [2] = 'Other' },
        Notes = [[
            Windows only.  Existence indicates that the file has a Zone.Identifier
            alternate data stream, which is used by some Windows browsers to mark
            downloaded files as possibly unsafe to run.  May be deleted to remove this
            stream.  Requires Win32API::File
        ]],
        Writable = 1,
        WritePseudo = 1,
        Protected = 1,
    },
    FileType = {
        Groups = { [2]='Other' },
        Priority = 2,
        Notes = [[
            a short description of the file type.  For many file types this is the just
            the uppercase file extension
        ]],
    },
    FileTypeExtension = {
        Groups = { [2]='Other' },
        Notes = [[
            a common lowercase extension for this file type, or uppercase with the -n
            option
        ]],
        PrintConv = function(_self, val) return lc(val) end,
    },
    HardLink = {
        Writable = 1,
        DelCheck = function() return "Can't delete" end,
        WriteOnly = 1,
        WritePseudo = 1,
        Protected = 1,
        Notes = [[
            this write-only tag is used to create a hard link with the specified name to
            the source file.  If the source file is edited, copied, renamed or moved in
            the same operation as writing HardLink, then the link is made to the updated
            file.  Note that subsequent editing of either hard-linked file by exiftool
            will break the link unless the -overwrite_original_in_place option is used
        ]],
        ValueConvInv = function(_self, val) return (perl.tr(val, '\\', '/')) end,
    },
    SymLink = {
        Writable = 1,
        DelCheck = function() return "Can't delete" end,
        WriteOnly = 1,
        WritePseudo = 1,
        Protected = 1,
        Notes = [[
            this write-only tag is used to create a symbolic link with the specified
            name to the source file.  If the source file is edited, copied, renamed or
            moved in the same operation as writing SymLink, then the link is made to the
            updated file.  The link uses an absolute path unless it is created in the
            current working directory.  Valid only for file systems that support
            symbolic links.  Note that subsequent editing of the file via the symbolic
            link by exiftool will cause the link to be replaced by the edited file
            without changing the original unless the -overwrite_original_in_place option
            is used
        ]],
        ValueConvInv = function(_self, val) return (perl.tr(val, '\\', '/')) end,
    },
    MIMEType = {
        Groups = { [2]='Other' },
        Notes = 'the MIME type of the source file',
    },
    ImageWidth = { Notes = 'the width of the image in number of pixels' },
    ImageHeight = { Notes = 'the height of the image in number of pixels' },
    XResolution = { Notes = 'the horizontal pixel resolution' },
    YResolution = { Notes = 'the vertical pixel resolution' },
    MaxVal = { Notes = 'maximum pixel value in PPM or PGM image' },
    EXIF = {
        Notes = [[
            the full EXIF data block from JPEG, PNG, JP2, MIE and MIFF images. This tag
            is generated only if specifically requested
        ]],
        Groups = { [0] = 'EXIF', [1] = 'EXIF' },
        Flags = { 'Writable', 'Protected', 'Binary', 'DelGroup' },
        WriteCheck = function(_self, _tagInfo, val)
            if perl.matches(val, [[^(II\x2a\0|MM\0\x2a)]]) then return nil end
            return 'Invalid EXIF data'
        end,
    },
    IPTC = {
        Notes = [[
            the full IPTC data block.  This tag is generated only if specifically
            requested
        ]],
        Groups = { [0] = 'IPTC', [1] = 'IPTC' },
        Flags = { 'Writable', 'Protected', 'Binary', 'DelGroup' },
        Priority = 0,  -- so main IPTC (which hopefully comes first) takes priority
        WriteCheck = function(_self, _tagInfo, val)
            if perl.matches(val, [[^(\x1c|\0+$)]]) then return nil end
            return 'Invalid IPTC data'
        end,
    },
    XMP = {
        Notes = [[
            the XMP data block, but note that extended XMP in JPEG images may be split
            into multiple blocks.  This tag is generated only if specifically requested
        ]],
        Groups = { [0] = 'XMP', [1] = 'XMP' },
        Flags = { 'Writable', 'Protected', 'Binary', 'DelGroup' },
        Priority = 0,  -- so main xmp (which usually comes first) takes priority
        WriteCheck = function(self, tagInfo, val)
            -- (Lua: the error, then the possibly changed value, as a CHECK_PROC)
            return require('lexiftool.XMP').CheckXMP(self, tagInfo, val)
        end,
    },
    FileModifyDate = {
        Description = 'File Modification Date/Time',
        Notes = [[
            the filesystem modification date/time.  Note that ExifTool may not be able
            to handle filesystem dates before 1970 depending on the limitations of the
            system's standard libraries
        ]],
        Groups = { [1]='System', [2]='Time' },
        Writable = 1,
        WritePseudo = 1,
        DelCheck = function() return "Can't delete" end,
        -- all writable pseudo-tags must be protected so -tagsfromfile fails with
        -- unrecognized files unless a pseudo tag is specified explicitly
        Protected = 1,
        Shift = 'Time',
        ValueConv = function(_self, val) return ExifTool.ConvertUnixTime(val, 1) end,
        ValueConvInv = function(_self, val) return ExifTool.GetUnixTime(val, 1) end,
        PrintConv = function(self, val) return self:ConvertDateTime(val) end,
        PrintConvInv = function(self, val)
            return require('lexiftool.Writer').InverseDateTime(self, val)
        end,
    },
    FileAccessDate = {
        Description = 'File Access Date/Time',
        Notes = [[
            the date/time of last access of the file.  Note that this access time is
            updated whenever any software, including ExifTool, reads the file
        ]],
        Groups = { [1]='System', [2]='Time' },
        ValueConv = function(_self, val) return ExifTool.ConvertUnixTime(val, 1) end,
        PrintConv = function(self, val) return self:ConvertDateTime(val) end,
    },
    FileCreateDate = {
        Description = 'File Creation Date/Time',
        Notes = [[
            the filesystem creation date/time.  Windows/Mac/Linux only.  In Windows, the
            file creation date/time is preserved by default when writing if
            Win32API::File and Win32::API are available.  On Mac, this tag is extracted
            only if it or the MacOS group is specifically requested or the API
            L<RequestAll|../ExifTool.html#RequestAll> option is set to 2 or higher.  On
            Linux, this tag is read-only and extracted only if the filesystem supports
            btime and "File::StatX" is available.  Requires "setfile" for writing on
            Mac, which may be installed by typing C<xcode-select --install> in the
            Terminal
        ]],
        Groups = { [1]='System', [2]='Time' },
        Writable = 1,
        WritePseudo = 1,
        DelCheck = function() return "Can't delete" end,
        Protected = 1, -- all writable pseudo-tags must be protected!
        Shift = 'Time',
        ValueConv = function(_self, val)
            if perl.osname() == 'darwin' then return val end
            return ExifTool.ConvertUnixTime(val, 1)
        end,
        ValueConvInv = function(_self, val)
            if perl.osname() == 'MSWin32' then return ExifTool.GetUnixTime(val, 1) end
            if perl.osname() == 'darwin' then return val end
            perl.warn("This tag is Windows/Mac only\n")
            return nil
        end,
        PrintConv = function(self, val) return self:ConvertDateTime(val) end,
        PrintConvInv = function(self, val)
            return require('lexiftool.Writer').InverseDateTime(self, val)
        end,
    },
    FileInodeChangeDate = {
        Description = 'File Inode Change Date/Time',
        Notes = [[
            the date/time when the file's directory information was last changed.
            Non-Windows systems only
        ]],
        Groups = { [1]='System', [2]='Time' },
        ValueConv = function(_self, val) return ExifTool.ConvertUnixTime(val, 1) end,
        PrintConv = function(self, val) return self:ConvertDateTime(val) end,
    },
    FilePermissions = {
        Groups = { [1]='System', [2]='Other' },
        Notes = [[
            r=read, w=write and x=execute permissions for the file owner, group and
            others.  The ValueConv value is an octal number so bit test operations on
            this value should be done in octal, eg. 'oct($filePermissions#) & 0200'
        ]],
        Writable = 1,
        WritePseudo = 1,
        DelCheck = function() return "Can't delete" end,
        Protected = 1, -- all writable pseudo-tags must be protected!
        ValueConv = function(_self, val) return sprintf('%.3o', val) end,
        ValueConvInv = function(_self, val) return perl.oct(val & 4095) end, -- (07777)
        PrintConv = function(_self, arg)
            local mask, val = 256, perl.oct(arg) -- (0400, oct(shift))
            local types = {
                [4096] = 'p',  -- FIFO                   (0010000)
                [8192] = 'c',  -- character special file (0020000)
                [16384] = 'd', -- directory              (0040000)
                [24576] = 'b', -- block special file     (0060000)
                [40960] = 'l', -- sym link               (0120000)
                [49152] = 's', -- socket link            (0140000)
            }
            local str = types[val & 61440] or '-' -- (0170000)
            while mask ~= 0 do
                for _, c in ipairs({ 'r', 'w', 'x' }) do
                    str = str .. ((val & mask) ~= 0 and c or '-')
                    mask = mask >> 1
                end
            end
            return str
        end,
        PrintConvInv = function(_self, str)
            local bit, val = 8, 0
            if perl.length(str) == 10 then str = perl.substr(str, 1) end
            if perl.length(str) ~= 9 then return nil end
            while bit >= 0 do
                for _, c in ipairs({ 'r', 'w', 'x' }) do
                    if perl.substr(str, 8 - bit, 1) == c then val = val | (1 << bit) end
                    bit = bit - 1
                end
            end
            return sprintf('%.3o', val)
        end,
    },
    FileAttributes = {
        Groups = { [1]='System', [2]='Other' },
        Notes = [[
            extracted only if specifically requested or the API L<SystemTags|../ExifTool.html#SystemTags> or L<RequestAll|../ExifTool.html#RequestAll>
            option is set.  2 or 3 values: 0. File type, 1. Attribute bits, 2. Windows
            attribute bits if Win32API::File is available
        ]],
        PrintHex = 1,
        PrintConvColumns = 2,
        PrintConv = { { -- stat device types (bitmask 0xf000)
            [0x0000] = 'Unknown',
            [0x1000] = 'FIFO',
            [0x2000] = 'Character',
            [0x3000] = 'Mux Character',
            [0x4000] = 'Directory',
            [0x5000] = 'XENIX Named',
            [0x6000] = 'Block',
            [0x7000] = 'Mux Block',
            [0x8000] = 'Regular',
            [0x9000] = 'VxFS Compressed',
            [0xa000] = 'Symbolic Link',
            [0xb000] = 'Solaris Shadow Inode',
            [0xc000] = 'Socket',
            [0xd000] = 'Solaris Door',
            [0xe000] = 'BSD Whiteout',
        },{ BITMASK = { -- stat attribute bits (bitmask 0x0e00)
            [9] = 'Sticky',
            [10] = 'Set Group ID',
            [11] = 'Set User ID',
        }},{ BITMASK = { -- Windows attribute bits
            [0] = 'Read Only',
            [1] = 'Hidden',
            [2] = 'System',
            [3] = 'Volume Label',
            [4] = 'Directory',
            [5] = 'Archive',
            [6] = 'Device',
            [7] = 'Normal',
            [8] = 'Temporary',
            [9] = 'Sparse File',
            [10] = 'Reparse Point',
            [11] = 'Compressed',
            [12] = 'Offline',
            [13] = 'Not Content Indexed',
            [14] = 'Encrypted',
        }} },
    },
    FileDeviceID = {
        Groups = { [1] = 'System', [2] = 'Other' },
        Notes = systemTagsNotes,
        PrintConv = function(_self, val) -- (major.minor)
            val = perl.int(val)
            return ((val >> 24) & 0xff) .. '.' .. (val & 0xffffff)
        end,
    },
    FileDeviceNumber = { Groups = { [1] = 'System', [2] = 'Other' }, Notes = systemTagsNotes },
    FileInodeNumber  = { Groups = { [1] = 'System', [2] = 'Other' }, Notes = systemTagsNotes },
    FileHardLinks    = { Groups = { [1] = 'System', [2] = 'Other' }, Notes = systemTagsNotes },
    FileUserID = {
        Groups = { [1] = 'System', [2] = 'Other' },
        Notes = [[
            extracted only if specifically requested or the API L<SystemTags|../ExifTool.html#SystemTags> or L<RequestAll|../ExifTool.html#RequestAll>
            option is set.  Returns user ID number with the -n option, or name
            otherwise.  May be written with either user name or number
        ]],
        Writable = 1,
        WritePseudo = 1,
        DelCheck = function() return "Can't delete" end,
        Protected = 1, -- all writable pseudo-tags must be protected!
        PrintConv = function(_self, val) return perl.getpwuid(val) or val end,
        PrintConvInv = function(_self, val)
            local uid = perl.getpwnam(val)
            if perlTruthy(uid) then return uid end
            if perl.isMatch(val, '[^0-9]') then return nil end
            return val
        end,
    },
    FileGroupID = {
        Groups = { [1] = 'System', [2] = 'Other' },
        Notes = [[
            extracted only if specifically requested or the API L<SystemTags|../ExifTool.html#SystemTags> or L<RequestAll|../ExifTool.html#RequestAll>
            option is set.  Returns group ID number with the -n option, or name
            otherwise.  May be written with either group name or number
        ]],
        Writable = 1,
        WritePseudo = 1,
        DelCheck = function() return "Can't delete" end,
        Protected = 1, -- all writable pseudo-tags must be protected!
        PrintConv = function(_self, val) return perl.getgrgid(val) or val end,
        PrintConvInv = function(_self, val)
            local gid = perl.getgrnam(val)
            if perlTruthy(gid) then return gid end
            if perl.isMatch(val, '[^0-9]') then return nil end
            return val
        end,
    },
    FileBlockSize    = { Groups = { [1] = 'System', [2] = 'Other' }, Notes = systemTagsNotes },
    FileBlockCount   = { Groups = { [1] = 'System', [2] = 'Other' }, Notes = systemTagsNotes },
    ExifByteOrder = {
        Writable = 1,
        DelCheck = function() return "Can't delete" end,
        Notes = [[
            represents the byte order of EXIF information.  May be written to set the
            byte order only for newly created EXIF segments
        ]],
        PrintConv = {
            II = 'Little-endian (Intel, II)',
            MM = 'Big-endian (Motorola, MM)',
        },
    },
    MakerNoteByteOrder = {
        Notes = 'byte order of maker notes.  Generated only if different from ExifByteOrder',
        PrintConv = {
            II = 'Little-endian (Intel, II)',
            MM = 'Big-endian (Motorola, MM)',
        },
    },
    ExifUnicodeByteOrder = {
        Writable = 1,
        WriteOnly = 1,
        DelCheck = function() return "Can't delete" end,
        Notes = [[
            specifies the byte order to use when writing EXIF Unicode text.  The EXIF
            specification is particularly vague about this byte ordering, and different
            applications use different conventions.  By default ExifTool writes Unicode
            text in EXIF byte order, but this write-only tag may be used to force a
            specific order.  Applies to the EXIF UserComment tag when writing special
            characters
        ]],
        PrintConv = {
            II = 'Little-endian (Intel, II)',
            MM = 'Big-endian (Motorola, MM)',
        },
    },
    Adobe = {
        Notes = [[
            the JPEG APP14 Adobe segment.  Extracted only if specified. See the
            L<JPEG Adobe Tags|JPEG.html#Adobe> for more information
        ]],
        Groups = { [0] = 'APP14', [1] = 'Adobe' },
        WriteGroup = 'Adobe',
        Flags = { 'Writable', 'Protected', 'Binary' },
    },
    CurrentIPTCDigest = {
        Notes = [[
            MD5 digest of existing IPTC data.  All zeros if IPTC exists but Digest::MD5
            is not installed.  Only calculated for IPTC in the standard location as
            specified by the L<MWG|http://www.metadataworkinggroup.org/>.  ExifTool
            automates the handling of this tag in the MWG module -- see the
            L<MWG Composite Tags|MWG.html> for details
        ]],
        ValueConv = function(_self, val) return (perl.unpack('H*', val)) end,
    },
    ExifToolVersion = {
        Description = 'ExifTool Version Number',
        Groups = allGroupsExifTool,
        Notes = 'the version of ExifTool currently running',
    },
    ICC_Profile = {
        Notes = [[
            the full ICC_Profile data block.  This tag is generated only if specifically
            requested
        ]],
        Groups = { [0] = 'ICC_Profile', [1] = 'ICC_Profile' },
        Flags = { 'Writable', 'Protected', 'Binary', 'DelGroup' },
        WriteCheck = function(_self, _tagInfo, val)
            return require('lexiftool.ICC_Profile').ValidateICC(val)
        end,
    },
    CanonVRD = {
        Notes = [[
            the full Canon DPP VRD trailer block.  This tag is generated only if
            specifically requested
        ]],
        Groups = { [0] = 'CanonVRD', [1] = 'CanonVRD' },
        Flags = { 'Writable', 'Protected', 'Binary', 'DelGroup' },
        Permanent = 0, -- (this is 1 by default for MakerNotes tags)
        WriteCheck = function(_self, _tagInfo, val)
            if perl.isMatch(val, [[^CANON OPTIONAL DATA\0]]) then return nil end
            return 'Invalid CanonVRD data'
        end,
    },
    CanonDR4 = {
        Notes = [[
            the full Canon DPP version 4 DR4 block.  This tag is generated only if
            specifically requested
        ]],
        Groups = { [0] = 'CanonVRD', [1] = 'CanonVRD' },
        Flags = { 'Writable', 'Protected', 'Binary' },
        Permanent = 0, -- (this is 1 by default for MakerNotes tags)
        WriteCheck = function(_self, _tagInfo, val)
            if perl.isMatch(val, [[^IIII[\x04|\x05]\0\x04\0]]) then return nil end
            return 'Invalid CanonDR4 data'
        end,
    },
    ProcessingTime = {
        Groups = { [0]='ExifTool', [1]='ExifTool', [2]='Other' },
        Notes = [[
            the clock time in seconds taken by ExifTool to extract information from this
            file.  Not generated unless specifically requested or the API L<RequestAll|../ExifTool.html#RequestAll>
            option is set.  Requires Time::HiRes
        ]],
        PrintConv = function(_self, val) return sprintf('%.3g s', val) end,
    },
    JPEGDigest = {
        Notes = [[
            an MD5 digest of the JPEG quantization tables is combined with the component
            sub-sampling values to generate the value of this tag.  The result is
            compared to known values in an attempt to deduce the originating software
            based only on the JPEG image data.  For performance reasons, this tag is
            generated only if specifically requested or the API L<RequestAll|../ExifTool.html#RequestAll> option is set
            to 3 or higher
        ]],
    },
    JPEGQualityEstimate = {
        Notes = [[
            an estimate of the IJG JPEG quality setting for the image, calculated from
            the quantization tables.  For performance reasons, this tag is generated
            only if specifically requested or the API L<RequestAll|../ExifTool.html#RequestAll> option is set to 3 or
            higher
        ]],
    },
    JPEGImageLength = {
        Notes = [[
            byte length of JPEG image without metadata.  For performance reasons, this
            tag is generated only if specifically requested or the API L<RequestAll|../ExifTool.html#RequestAll> option
            is set to 3 or higher
        ]],
    },
    -- Validate (added from Validate.pm)
    Now = {
        Groups = { [0]='ExifTool', [1]='ExifTool', [2]='Time' },
        Notes = [[
            the current date/time.  Useful when setting the tag values, eg.
            C<"-modifydate<now">.  Not generated unless specifically requested or the
            API L<RequestAll|../ExifTool.html#RequestAll> option is set
        ]],
        PrintConv = function(self, val) return self:ConvertDateTime(val) end,
    },
    NewGUID = {
        Groups = { [0] = 'ExifTool', [1] = 'ExifTool', [2] = 'Other' },
        Notes = [[
            generates a new, random GUID with format
            YYYYmmdd-HHMM-SSNN-PPPP-RRRRRRRRRRRR, where Y=year, m=month, d=day, H=hour,
            M=minute, S=second, N=file sequence number in hex, P=process ID in hex, and
            R=random hex number; without dashes with the -n option.  Not generated
            unless specifically requested or the API L<RequestAll|../ExifTool.html#RequestAll> option is set
        ]],
        PrintConv = function(_self, val) return (perl.subst(val, [[(.{8})(.{4})(.{4})(.{4})]], '$1-$2-$3-$4-')) end,
    },
    NewUUID = {
        Groups = { [0] = 'ExifTool', [1] = 'ExifTool', [2] = 'Other' },
        Notes = [[
            generates a version 4 "random", variant 1 UUID as per RFC 9562, Section 5.4.
            Not generated unless specifically requested or the API L<RequestAll|../ExifTool.html#RequestAll>
            option is set
        ]],
        PrintConv = function(_self, val) return (perl.subst(val, [[(.{8})(.{4})(.{4})(.{4})]], '$1-$2-$3-$4-')) end,
    },
    PreviewImage = {
        Notes = 'JPEG-format embedded preview image',
        Groups = { [2] = 'Preview' },
        Writable = 1,
        WriteCheck = function(self, _tagInfo, val) return self:CheckImage(val) end,
        WriteGroup = 'All',
        -- can't delete, so set to empty string and return no error
        DelCheck = function(_self) return nil, '' end,
        -- accept either scalar or scalar reference
        RawConv = function(self, val, tag)
            val = self:ValidateImage(type(val) == 'table' and val.value or val, tag)
            if val == nil then return nil end
            return { ref = 'SCALAR', value = val }
        end,
    },
    ThumbnailImage = {
        Groups = { [2] = 'Preview' },
        Notes = 'JPEG-format embedded thumbnail image',
        RawConv = function(self, val, tag) return self:ValidateImage(val, tag) end,
    },
    OtherImage = {
        Groups = { [2] = 'Preview' },
        Notes = 'other JPEG-format embedded image',
        RawConv = function(self, val, tag) return self:ValidateImage(val, tag) end,
    },
    PreviewPNG = {
        Groups = { [2] = 'Preview' },
        Notes = 'PNG-format embedded preview image',
        Binary = 1,
    },
    PreviewWMF = {
        Groups = { [2] = 'Preview' },
        Notes = 'WMF-format embedded preview image',
        Binary = 1,
    },
    PreviewTIFF = {
        Groups = { [2] = 'Preview' },
        Notes = 'TIFF-format embedded preview image',
        Binary = 1,
    },
    PreviewPDF = {
        Groups = { [2] = 'Preview' },
        Notes = 'PDF-format embedded preview image',
        Binary = 1,
    },
    PreviewJXL = {
        Groups = { [2] = 'Preview' },
        Notes = 'JXL-format embedded preview image',
        Binary = 1,
    },
    ID3Size = { Notes = 'size of the ID3 data block' },
    Geotag = {
        Writable = 1,
        WriteOnly = 1,
        WriteNothing = 1,
        AllowGroup = '(exif|gps|xmp|xmp-exif)',
        Notes = [[
            this write-only tag is used to define the GPS track log data or track log
            file name.  Currently supported track log formats are GPX, NMEA RMC/GGA/GLL,
            KML, IGC, Garmin XML and TCX, Magellan PMGNTRK, Honeywell PTNTHPR, Winplus
            Beacon text, Bramor gEO, 70Mai text, Google Takeout JSON, and CSV log files.
            May be set to the special value of "DATETIMEONLY" (all caps) to set GPS
            date/time tags if no input track points are available.  See
            L<geotag.html|../geotag.html> for details
        ]],
        DelCheck = function(self, _tagInfo, wantGroup)
            local Geotag = require('lexiftool.Geotag')
            -- delete associated tags
            return Geotag.SetGeoValues(self, nil, wantGroup)
        end,
        ValueConvInv = function(self, val)
            local Geotag = require('lexiftool.Geotag')
            -- always warn because this tag is never set (warning is "\n" on success)
            local result = Geotag.LoadTrackLog(self, val)
            if result == nil then return '' end      -- deleting geo tags
            if type(result) == 'table' then return result end -- geotag data hash reference
            error(result .. '\n', 0)                 -- error string
        end,
    },
    Geotime = {
        Writable = 1,
        WriteOnly = 1,
        AllowGroup = '(exif|gps|xmp|xmp-exif|quicktime|keys|itemlist|userdata)',
        Notes = [[
            this write-only tag is used to define a date/time for interpolating a
            position in the GPS track specified by the Geotag tag.  Writing this tag
            causes GPS information to be written into the EXIF or XMP of the target
            files.  The local system timezone is assumed if the date/time value does not
            contain a timezone.  May be deleted to delete associated GPS tags.  A group
            name of "EXIF" or "XMP" may be specified to write or delete only EXIF or XMP
            GPS tags
        ]],
        DelCheck = function(self, _tagInfo, wantGroup)
            local Geotag = require('lexiftool.Geotag')
            -- delete associated tags
            return Geotag.SetGeoValues(self, nil, wantGroup)
        end,
        ValueConvInv = function(self, val, wantGroup)
            local Geotag = require('lexiftool.Geotag')
            error(Geotag.SetGeoValues(self, val, wantGroup) .. '\n', 0)
        end,
    },
    Geosync = {
        Writable = 1,
        WriteOnly = 1,
        WriteNothing = 1,
        AllowGroup = '(exif|gps|xmp|xmp-exif)',
        Shift = 'Time', -- enables "+=" syntax as well as "=+"
        Notes = [[
            this write-only tag specifies a time difference to add to Geotime for
            synchronization with the GPS clock.  For example, set this to "-12" if the
            camera clock is 12 seconds faster than GPS time.  Input format is
            "[+-][[[DD ]HH:]MM:]SS[.ss]".  Additional features allow calculation of time
            differences and time drifts, and extraction of synchronization times from
            image files.  See the L<geotagging documentation|../geotag.html> for details
        ]],
        ValueConvInv = function(self, val)
            local Geotag = require('lexiftool.Geotag')
            return Geotag.ConvertGeosync(self, val)
        end,
    },
    ForceWrite = {
        Groups = { [0] = '*', [1] = '*', [2] = '*' },
        Writable = 1,
        WriteOnly = 1,
        Notes = [[
            write-only tag used to force metadata in a file to be rewritten even if no
            tag values are changed.  May be set to "EXIF", "IPTC", "XMP" or "PNG" to
            force the corresponding metadata type to be rewritten, "FixBase" to cause
            EXIF to be rewritten only if the MakerNotes offset base was fixed, or "All"
            to rewrite all of these metadata types.  Values are case insensitive, and
            multiple values may be separated with commas, eg. C<-ForceWrite=exif,xmp>
        ]],
    },
    EmbeddedVideo = { Groups = { [0] = 'Trailer', [2] = 'Video' } },
    Trailer = {
        Groups = { [0] = 'Trailer' },
        Notes = [[
            the full JPEG trailer data block.  Extracted only if specifically requested
            or the API L<RequestAll|../ExifTool.html#RequestAll> option is set to 3 or higher
        ]],
        Writable = 1,
        Protected = 1,
    },
    PageCount = { Notes = 'the number of pages in a multi-page TIFF document' },
    SphericalVideoXML = {
        Groups = { [0] = 'QuickTime', [1] = 'GSpherical', [2] = 'Video' },
        -- (group 1 is 'GSpherical' to trigger creation of this tag when writing,
        -- but when reading the family 1 group is the track number)
        Flags = { 'Writable', 'Binary', 'Protected' },
        Notes = [[
            the SphericalVideoXML block from MP4/MOV videos.  This tag is generated only
            if specifically requested
        ]],
    },
    ImageDataHash = {
        Notes = [[
            Hash of image data. Generated only if specifically requested for JPEG, TIFF,
            PNG, CRW, CR3, MRW, RAF, X3F, IIQ, JP2, JXL, HEIC and AVIF images, MOV/MP4
            videos, and some RIFF-based files such as AVI, WAV and WEBP.  The hash
            algorithm is set by the API L<ImageHashType|../ExifTool.html#ImageHashType> option, and is 'MD5' by default.
            The hash includes the main image data, plus JpgFromRaw/OtherImage for some
            formats, but does not include ThumbnailImage or PreviewImage.  Includes
            video and audio data for MOV/MP4.  The L<XMP-et:OriginalImageHash and
            XMP-et:OriginalImageHashType tags|XMP.html#ExifTool> provide a way to store
            the this hash value and the hash type in the file
        ]],
    },
    Geolocate = {
        Writable = 1,
        WriteOnly = 1,
        WriteNothing = 1,
        AllowGroup = '(exif|gps|xmp|xmp-exif|xmp-iptcext|xmp-iptccore|xmp-photoshop|iptc|quicktime|itemlist|keys|userdata)',
        Notes = [[
            this write-only tag may be used to write geolocation city, region, country
            code and country based in input GPS coordinates, or to write GPS
            coordinates based on geolocation name.  See the
            L<Writing section of the Geolocation page|../geolocation.html#Write> for
            details.  This tag is writable regardless of the API L<Geolocation|../ExifTool.html#Geolocation>
            option setting
        ]],
        DelCheck = function(self, _tagInfo, wantGroup)
            local tags = require('lexiftool.Writer').GetGeolocateTags(self, wantGroup)
            for _, tag in ipairs(tags) do self:SetNewValue(tag) end
            return ''
        end,
        ValueConvInv = function(self, val, wantGroup)
            local Geolocation = require('lexiftool.Geolocation')
            Geolocation.init()  -- (the module's load-time statements)
            -- write this tag later if geotagging
            if perl.isMatch(val, [[(?i)\bgeotag\b]]) then return val end
            val = val .. ',both'
            local opts = self.OPTIONS
            local cities, dist = Geolocation.Geolocate(self:Encode(val, 'UTF8'), opts)
            if not cities then return '' end
            if #cities > 1 and perlTruthy(self:Warn('Multiple matching cities found', 2)) then
                perl.warn(self.VALUE.Warning .. "\n")
                return ''
            end
            local geo = table.pack(Geolocation.GetEntry(cities[1], opts.Lang))
            local tags = require('lexiftool.Writer').GetGeolocateTags(self, wantGroup, dist and 0 or 1)
            local geoNum = { City = 0, Province = 1, State = 1, Code = 3, Country = 4,
                             Coordinates = 89, Latitude = 8, Longitude = 9 }
            local value
            for _, tag in ipairs(tags) do
                local isGPS, g1 = perl.isMatch(tag, [[GPS(Coordinates|Latitude|Longitude)?]])
                local okCode, c1 = perl.isMatch(tag, [[(Code)]])
                local okName, n1 = perl.isMatch(tag, [[(City|Province|State|Country)]])
                if isGPS then
                    -- (geo[] is 1-based: upstream's $geo[N] is geo[N + 1])
                    if geoNum[g1] == 89 then
                        value = ExifTool.NumStr(geo[9]) .. ',' .. ExifTool.NumStr(geo[10])
                    else
                        value = geo[(geoNum[g1] or 0) + 1]
                    end
                elseif okCode or okName then
                    value = geo[geoNum[okCode and c1 or n1] + 1]
                    if value == nil then goto nextTag end
                    value = self:Decode(value, 'UTF8')
                    if tag == 'iptc:Country-PrimaryLocationCode' then value = value .. ' ' end -- (IPTC requires 3-char code)
                elseif perl.isMatch(tag, [[LocationName]]) then
                    value = geo[1]
                    if not perlTruthy(value) then goto nextTag end
                    if perlTruthy(geo[2]) then value = value .. ', ' .. geo[2] end
                    if perlTruthy(geo[5]) then value = value .. ', ' .. geo[5] end
                    value = self:Decode(value, 'UTF8')
                else
                    goto nextTag -- (shouldn't happen)
                end
                self:SetNewValue(tag, value, { Type = 'PrintConv' })
                ::nextTag::
            end
            return ''
        end,
        PrintConvInv = function(_self, val)
            local args = perl.split([[\s*,\s*]], val)
            local lat = 1
            for i, a in ipairs(args) do
                if perl.isMatch(a, [[^[-+]?\d]]) then
                    local reals = perl.findAll(a, [[\.\d+]])
                    if #reals <= 1 then -- (allow floating "lat lon" format)
                        args[i] = require('lexiftool.GPS').ToDegrees(a, 1, lat == 1 and 'lat' or 'lon')
                        lat = lat ~ 1
                    end
                end
            end
            return perl.join(',', args)
        end,
    },
    XML = {
        Notes = 'the XML data block, extracted for some file types',
        Groups = { [0]='XML', [1]='XML' },
        Binary = 1,
    },
    JUMBF = {
        Notes = 'the C2PA JUMBF data block, extracted only if specifically requested',
        Groups = { [0] = 'JUMBF', [1] = 'JUMBF' },
        Binary = 1,
    },
    NumPlanes   = { Notes = 'number of color planes' },
    GeolocationBearing  = { Groups = geoInfoGroups,
        Notes = [[
            compass bearing to GeolocationCity center. Geolocation tags are
            generated only if API L<Geolocation|../ExifTool.html#Geolocation> option is set
        ]],
    },
    -- (upstream keeps each of these on one line; the four with a ValueConv
    --  are wrapped here to stay inside this port's line-length limit)
    GeolocationCity     = { Groups = geoInfoGroups, Notes = 'name of city nearest to the current GPS coordinates',
        ValueConv = function(self, val) return self:Decode(val, 'UTF8') end },
    GeolocationRegion   = { Groups = geoInfoGroups, Notes = 'geolocation state, province or region',
        ValueConv = function(self, val) return self:Decode(val, 'UTF8') end },
    GeolocationSubregion= { Groups = geoInfoGroups, Notes = 'geolocation county or subregion',
        ValueConv = function(self, val) return self:Decode(val, 'UTF8') end },
    GeolocationCountry  = { Groups = geoInfoGroups, Notes = 'geolocation country name',
        ValueConv = function(self, val) return self:Decode(val, 'UTF8') end },
    GeolocationCountryCode={Groups = geoInfoGroups, Notes = 'geolocation country code' },
    GeolocationTimeZone = { Groups = geoInfoGroups, Notes = 'geolocation time zone ID' },
    GeolocationFeatureCode={Groups = geoInfoGroups, Notes = 'geolocation feature code, see L<http://www.geonames.org/export/codes.html#P>' },
    GeolocationFeatureType={Groups = geoInfoGroups, Notes = 'geolocation feature type' },
    GeolocationPopulation={ Groups = geoInfoGroups, Notes = 'city population rounded to 2 significant digits' },
    GeolocationDistance = { Groups = geoInfoGroups, Notes = 'distance in km from current GPS to city',
        PrintConv = function(_self, val) return val .. ' km' end },
    GeolocationPosition = { Groups = geoInfoGroups, Notes = 'approximate GPS coordinates of city',
        PrintConv = function(_self, val) return (perl.str(val):gsub(' ', ', ', 1)) end,
    },
    GeolocationWarning  = { Groups = geoInfoGroups },
}

-- tags defined by UserParam option (added at runtime)
ExifTool.UserParam = {
    GROUPS = { [0] = 'UserParam', [1] = 'UserParam', [2] = 'Other' },
    PRIORITY = 0,
}

-- YCbCrSubSampling values (used by JPEG SOF, EXIF and XMP)
-- (port: upstream's package hashes %Image::ExifTool::JPEG::yCbCrSubSampling
--  and %Image::ExifTool::JPEG::SOF, defined here as upstream does; JPEG.lua
--  carries them under its own name, and GetTagTable finds
--  'lexiftool.JPEG.SOF' here without loading JPEG.lua)
ExifTool.JPEG = { }
ExifTool.JPEG.yCbCrSubSampling = {
    ['1 1'] = 'YCbCr4:4:4 (1 1)', -- #PH
    ['2 1'] = 'YCbCr4:2:2 (2 1)', -- #14 in Exif.pm
    ['2 2'] = 'YCbCr4:2:0 (2 2)', -- #14 in Exif.pm
    ['4 1'] = 'YCbCr4:1:1 (4 1)', -- #14 in Exif.pm
    ['4 2'] = 'YCbCr4:1:0 (4 2)', -- #PH
    ['1 2'] = 'YCbCr4:4:0 (1 2)', -- #PH
    ['1 4'] = 'YCbCr4:4:1 (1 4)', -- #JD
    ['2 4'] = 'YCbCr4:2:1 (2 4)', -- #JD
}

-- define common JPEG segments here to avoid overhead of loading JPEG module

-- JPEG SOF (start of frame) tags
-- (ref http://www.w3.org/Graphics/JPEG/itu-t81.pdf)
ExifTool.JPEG.SOF = {
    GROUPS = { [0] = 'File', [1] = 'File', [2] = 'Image' },
    NOTES = 'This information is extracted from the JPEG Start Of Frame segment.',
    VARS = { ID_FMT = 'none' }, -- tag ID's aren't meaningful for these tags
    EncodingProcess = {
        PrintHex = 1,
        PrintConv = {
            [0x0] = 'Baseline DCT, Huffman coding',
            [0x1] = 'Extended sequential DCT, Huffman coding',
            [0x2] = 'Progressive DCT, Huffman coding',
            [0x3] = 'Lossless, Huffman coding',
            [0x5] = 'Sequential DCT, differential Huffman coding',
            [0x6] = 'Progressive DCT, differential Huffman coding',
            [0x7] = 'Lossless, Differential Huffman coding',
            [0x9] = 'Extended sequential DCT, arithmetic coding',
            [0xa] = 'Progressive DCT, arithmetic coding',
            [0xb] = 'Lossless, arithmetic coding',
            [0xd] = 'Sequential DCT, differential arithmetic coding',
            [0xe] = 'Progressive DCT, differential arithmetic coding',
            [0xf] = 'Lossless, differential arithmetic coding',
        },
    },
    BitsPerSample = {},
    ImageHeight = {},
    ImageWidth = {},
    ColorComponents = {},
    YCbCrSubSampling = {
        Notes = 'calculated from components table',
        PrintConv = ExifTool.JPEG.yCbCrSubSampling,
    },
}

compositeID = { }    -- lookup for new ID's of Composite tags based on original ID

-- User-defined tag tables: upstream's package Image::ExifTool::UserDefined
-- (e.g. `%Image::ExifTool::UserDefined::myXMPns` in XMP.t), which a config
-- file or the calling script fills.  Perl keeps these in the package's own
-- symbol table, apart from the `%Image::ExifTool::UserDefined` hash of tags to
-- add to existing tables (ExifTool.UserDefined, see TagLookup.lua); Lua has
-- one namespace, so they live here, and GetTagTable resolves the table name
-- 'lexiftool.UserDefined.<name>' to them.
ExifTool.UserDefinedTables = { }
-- New tag tables a config file defines in another package
-- (`%Image::ExifTool::XMP::myns = (...)`), by the port's table name: upstream's
-- GetTagTable takes a package hash that exists without loading the module,
-- and a module that defines a table of that name replaces it when it loads
-- -- so GetTagTable takes these where the module has no table of the name.
ExifTool.UserDefinedPackageTables = { }
-- (upstream %Image::ExifTool::UserDefined::Options, the default options a
--  config file sets; nil until something defines them)
ExifTool.UserDefinedOptions = nil
-- (port artifact: upstream's spelling of each table name a config file
--  named, keyed by the port's, for GetTagTable's "Can't find table")
configTableNames = { }

-- headers for various segment types
-- JPEG APP1 EXIF header (upstream $exifAPP1hdr)
local exifAPP1hdr = 'Exif\0\0'
-- JPEG APP1 XMP header (upstream $xmpAPP1hdr)
local xmpAPP1hdr = 'http://ns.adobe.com/xap/1.0/\0'
-- (published as upstream's package variables $Image::ExifTool::exifAPP1hdr
--  and $Image::ExifTool::xmpAPP1hdr, which other modules read)
ExifTool.exifAPP1hdr = exifAPP1hdr
ExifTool.xmpAPP1hdr = xmpAPP1hdr
-- JPEG APP1 Extended-XMP header (upstream $xmpExtAPP1hdr)
local xmpExtAPP1hdr = 'http://ns.adobe.com/xmp/extension/\0'
-- JPEG APP13 Photoshop headers (upstream $psAPP13hdr, $psAPP13old)
local psAPP13hdr = 'Photoshop 3.0\0'
local psAPP13old = 'Adobe_Photoshop2.5:'
-- (published like the two above: Writer.pl's WriteJPEG reads them)
ExifTool.xmpExtAPP1hdr = xmpExtAPP1hdr
ExifTool.psAPP13hdr = psAPP13hdr

-- JPEG JFIF APP0 definitions (%Image::ExifTool::JFIF::Main)
ExifTool.JFIF = {
    Main = {
        PROCESS_PROC = false, -- predeclaration, see below for implementation
        WRITE_PROC = false,   -- predeclaration, see below for implementation
        CHECK_PROC = false,   -- predeclaration, see below for implementation
        GROUPS = { [0] = 'JFIF', [1] = 'JFIF', [2] = 'Image' },
        DATAMEMBER = { 2, 3, 5 },
        [0] = {
            Name = 'JFIFVersion',
            Format = 'int8u[2]',
            PrintConv = function(_self, val) return sprintf('%d.%.2d', table.unpack(perl.split(' ', val))) end,
            Mandatory = 1,
        },
        [2] = {
            Name = 'ResolutionUnit',
            Writable = 1,
            -- stash the raw unit so WriteExif can seed a new IFD0's
            -- ResolutionUnit from the JFIF density (upstream
            -- `$$self{JFIFResolutionUnit} = $val`)
            RawConv = function(self, val) self.JFIFResolutionUnit = val return val end,
            PrintConv = {
                [0] = 'None',
                [1] = 'inches',
                [2] = 'cm',
            },
            -- upstream: `Priority => -1` -- loses to any other same-named
            -- tag (e.g. IFD0's real ResolutionUnit, Priority 0) so a bogus
            -- JFIF density doesn't win over the EXIF value
            Priority = -1,
            Mandatory = 1,
        },
        [3] = {
            Name = 'XResolution',
            Format = 'int16u',
            Writable = 1,
            Priority = -1,
            -- stash the raw density so WriteExif can seed a new IFD0's
            -- XResolution from the JFIF density (upstream
            -- `$$self{JFIFXResolution} = $val`)
            RawConv = function(self, val) self.JFIFXResolution = val return val end,
            Mandatory = 1,
        },
        [5] = {
            Name = 'YResolution',
            Format = 'int16u',
            Writable = 1,
            Priority = -1,
            -- stash the raw density so WriteExif can seed a new IFD0's
            -- YResolution from the JFIF density (upstream
            -- `$$self{JFIFYResolution} = $val`)
            RawConv = function(self, val) self.JFIFYResolution = val return val end,
            Mandatory = 1,
        },
        [7] = {
            Name = 'ThumbnailWidth',
            RawConv = function(self, val)
                if perlTruthy(val) then self.JFIFThumbnailWidth = val return val end
                return nil
            end,
        },
        [8] = {
            Name = 'ThumbnailHeight',
            RawConv = function(self, val)
                if perlTruthy(val) then self.JFIFThumbnailHeight = val return val end
                return nil
            end,
        },
        [9] = {
            Name = 'ThumbnailTIFF',
            Groups = { [2] = 'Preview' },
            Format = 'undef[3*($val{7}||0)*($val{8}||0)]',
            Notes = 'raw RGB thumbnail data, extracted as a TIFF image',
            RawConv = function(_self, val) if perl.length(val) > 0 then return val end return nil end,
            ValueConv = function(self, val)
                local len = perl.length(val)
                if not perlTruthy(self:Options('Binary')) then
                    return { ref = 'SCALAR', value = 'Binary data ' .. len .. ' bytes' }
                end
                local img = ExifTool.MakeTiffHeader(self.JFIFThumbnailWidth, self.JFIFThumbnailHeight, 3, 8) .. val
                return { ref = 'SCALAR', value = img }
            end,
        },
    },
    Extension = {
        GROUPS = { [0] = 'JFIF', [1] = 'JFXX', [2] = 'Image' },
        NOTES = 'Thumbnail images extracted from the JFXX segment.',
        [0x10] = {
            Name = 'ThumbnailImage',
            Groups = { [2] = 'Preview' },
            Notes = 'JPEG-format thumbnail image',
            -- (ValidateImage takes and returns the image itself; the
            --  reference upstream's `\$val` makes is built here)
            RawConv = function(self, val, tag)
                local img = self:ValidateImage(val, tag)
                if img == nil then return nil end
                return { ref = 'SCALAR', value = img }
            end,
        },
        [0x11] = { -- (untested)
            Name = 'ThumbnailTIFF',
            Groups = { [2] = 'Preview' },
            Notes = 'raw palette-color thumbnail data, extracted as a TIFF image',
            RawConv = function(_self, val)
                if perl.length(val) > 770 and not perl.isMatch(val, [[^\0\0]]) then return val end
                return nil
            end,
            ValueConv = function(et, val)
                local len = perl.length(val)
                if not perlTruthy(et:Options('Binary')) then
                    return { ref = 'SCALAR', value = 'Binary data ' .. len .. ' bytes' }
                end
                local w, h = perl.unpack('CC', val)
                local img = ExifTool.MakeTiffHeader(w, h, 1, 8, nil, substr(val, 2, 768)) .. substr(val, 770)
                return { ref = 'SCALAR', value = img }
            end,
        },
        [0x13] = {
            Name = 'ThumbnailTIFF',
            Groups = { [2] = 'Preview' },
            Notes = 'raw RGB thumbnail data, extracted as a TIFF image',
            RawConv = function(_self, val)
                if perl.length(val) > 2 and not perl.isMatch(val, [[^\0\0]]) then return val end
                return nil
            end,
            ValueConv = function(et, val)
                local len = perl.length(val)
                if not perlTruthy(et:Options('Binary')) then
                    return { ref = 'SCALAR', value = 'Binary data ' .. len .. ' bytes' }
                end
                local w, h = perl.unpack('CC', val)
                local img = ExifTool.MakeTiffHeader(w, h, 3, 8) .. substr(val, 2)
                return { ref = 'SCALAR', value = img }
            end,
        },
    },
    -- Apple may add "AMPF" to the end of the JFIF record,
    -- possibly indicating the existence of MPF images (ref forum12677)
}

--------------------------------------------------------------------------------
-- Module statics: byte order + binary readers (Perl :DataAccess subset).
--------------------------------------------------------------------------------

--------------------------------------------------------------------------------
-- Return true if this is a RAW image file type
-- (upstream AUTOLOADs it from Writer.pl; the body is in Writer.lua)
function ExifTool.IsRawType(self)
    return ExifTool.DoAutoLoad('Image::ExifTool::IsRawType', self)
end

--------------------------------------------------------------------------------
-- Make TIFF header for raw data
-- (upstream AUTOLOADs it from Writer.pl; the body is in Writer.lua)
function ExifTool.MakeTiffHeader(w, h, cols, bits, res, cmap)
    return ExifTool.DoAutoLoad('Image::ExifTool::MakeTiffHeader', w, h, cols, bits, res, cmap)
end

--------------------------------------------------------------------------------
-- Inverse date/time conversion (for writing date/time tags)
-- (upstream AUTOLOADs it from Writer.pl; the body is in Writer.lua)
function ExifTool.InverseDateTime(self, val, tzFlag, dateOnly)
    return ExifTool.DoAutoLoad('Image::ExifTool::InverseDateTime', self, val, tzFlag, dateOnly)
end

--------------------------------------------------------------------------------
-- Return current time in EXIF format
-- (upstream AUTOLOADs it from Writer.pl; the body is in Writer.lua)
function ExifTool.TimeNow(self, tzFlag)
    return ExifTool.DoAutoLoad('Image::ExifTool::TimeNow', self, tzFlag)
end

--------------------------------------------------------------------------------
-- Generate a new, random GUID
-- (upstream AUTOLOADs it from Writer.pl; the body is in Writer.lua)
function ExifTool.NewGUID()
    return ExifTool.DoAutoLoad('Image::ExifTool::NewGUID')
end

--------------------------------------------------------------------------------
-- Generate a version 4 ("random"), variant 1 UUID
-- (upstream AUTOLOADs it from Writer.pl; the body is in Writer.lua)
function ExifTool.NewUUID()
    return ExifTool.DoAutoLoad('Image::ExifTool::NewUUID')
end

--------------------------------------------------------------------------------
-- Add data to hash checksum
-- (upstream AUTOLOADs it from Writer.pl; the body is in Writer.lua)
function ExifTool.ImageDataHash(self, raf, size, type_, noMsg)
    return ExifTool.DoAutoLoad('Image::ExifTool::ImageDataHash', self, raf, size, type_, noMsg)
end

-- Perl SV-style number stringification: integers print without a decimal
-- point, floats with Perl's %.15g, Inf/NaN as 'Inf'/'-Inf'/'NaN' -- the
-- facade's perl.str (a non-number is passed through tostring() as before).
function ExifTool.NumStr(v)
    if type(v) ~= 'number' then return perl.str(v) end
    return perl.str(v)
end

-- Composite tags (accumulation of all Composite tag tables)
ExifTool.Composite = {
    GROUPS = { [0] = 'Composite', [1] = 'Composite' },
    VARS = { ID_FMT = 'none' }, -- want empty tagID's for Composite tags
    WRITE_PROC = ExifTool.DummyWriteProc,
}

--------------------------------------------------------------------------------
-- Tag table registry (upstream GetTagTable / SetupTagTable / GetTagInfo)
--------------------------------------------------------------------------------

-- static private ExifTool variables

allTables = {}   -- list of all tables loaded (except Composite tags)
tableOrder = {}  -- order the tables were loaded
ExifTool.tableOrder = tableOrder -- (package variable, `@tableOrder` in :Vars: BuildTagLookup.pm reads it)

--------------------------------------------------------------------------------
-- Warnings / errors / verbose
--------------------------------------------------------------------------------
-- Warning handler routines (warning string stored in $evalWarning)
-- (Lua: $evalWarning is the module field ExifTool.evalWarning; a caller sets
--  perl.SIG.__WARN__ = ExifTool.SetWarning where upstream localizes
--  $SIG{'__WARN__'})
--
-- Set warning message
-- Inputs: 0) warning string (undef to reset warning)
function ExifTool.SetWarning(str) ExifTool.evalWarning = str end

-- Get warning message
function ExifTool.GetWarning() return ExifTool.evalWarning end

-- Clean unnecessary information (line number, LF) from warning
-- Inputs: 0) warning string or undef to use $evalWarning
-- Returns: cleaned warning
function ExifTool.CleanWarning(str)
    if str == nil then
        if ExifTool.evalWarning == nil then return nil end
        str = ExifTool.evalWarning
    end
    -- truncate at first " at " for warnings like "syntax error at (eval 80) line 1, at EOF"
    local m = perl.matches(str, [[(?s)(.*?) at ]])
    if m then str = m end
    str = perl.subst(str, [[(?s)\s+$]], '')
    return str
end

--------------------------------------------------------------------------------
-- Object lifecycle
--------------------------------------------------------------------------------
--=============================================================================
-- New - create new ExifTool object
-- Inputs: 0) reference to exiftool object or ExifTool class name
-- Returns: blessed ExifTool object ref
function ExifTool.new(that)
    ExifTool.LoadConfigFiles()  -- (port: upstream loads it with the module)
    perl.localeRefresh()        -- (port: numbers print with '.' and strings
                                --  sort as bytes whatever the host's locale,
                                --  see perl.lua DECPT and BYTE_ORDER)
    local class = type(that) == 'table' and (getmetatable(that) or that) or ExifTool -- (ref($that) || $that || 'Image::ExifTool')
    local self = setmetatable({ }, class)

    -- make sure our main Exif tag table has been loaded
    ExifTool.GetTagTable('lexiftool.Exif.Main')

    self:ClearOptions()      -- create default options hash
    self.VALUE = { }        -- must initialize this for warning messages
    self.PATH = { }         -- (this too)
    self.DEL_GROUP = { }    -- lookup for groups to delete when writing
    self.SAVE_COUNT = 0     -- count calls to SaveNewValues()
    self.NV_COUNT = 0       -- count of NEW_VALUE entries
    self.FILE_SEQUENCE = 0  -- sequence number for files when reading
    self.FILES_WRITTEN = 0  -- count of files successfully written
    self.INDENT2 = ''       -- indentation of verbose messages from SetNewValue
    self.ALT_EXIFTOOL = { } -- alternate exiftool objects
    -- (port: Lua has no autovivification -- Warn/FoundTag/GetValue on an
    --  object that has not extracted anything yet use these members of Init,
    --  which Perl creates on first access)
    self.FILE_ORDER = { }   -- * hash of tag order in file
    self.BOTH       = { }   -- * hash for Value/PrintConv values of Require'd tags
    self.TAG_INFO   = { }   -- * hash of tag information
    self.TAG_EXTRA  = { }   -- * hash of extra tag information (dynamic group names)
    self.PRIORITY   = { }   -- * priority of current tags
    self.LIST_TAGS  = { }   -- hash of tagInfo refs for active List-type tags
    self.DUPL_TAG   = { }   -- last-used index for duplicate-tag keys
    self.WAS_WARNED = { }   -- number of times each warning was issued
    self.COMP_KEYS  = { }   -- lookup for tag keys used in Composite tags
    self.INDENT = ''        -- (undef until Init sets the initial indent, so
                            --  verbose messages from SetNewValue have none)

    -- initialize our new groups for writing
    self:SetNewGroups(table.unpack(defaultWriteGroups))

    return self
end

--=============================================================================
-- Functions below this are not part of the public API

-- (upstream %static_vars: package-level variables reset for each new file;
--  published on the module table since FlashPix.pm writes
--  $static_vars{OverrideFileDescription}, read by the description form of
--  GetFileType)
ExifTool.static_vars = {}

--------------------------------------------------------------------------------
-- ImageInfo - return specified information from image file
-- Inputs: 0) [optional] ExifTool object reference
--         1) filename, file reference, RAF reference, or scalar data reference
--         2-N) list of tag names to find (or tag list reference or options reference)
-- Returns: reference to hash of tag/value pairs (with "Error" entry on error)
-- Notes:
--   - if no tags names are specified, the values of all tags are returned
--   - tags may be specified with leading '-' to exclude, or trailing '#' for ValueConv
--   - can pass a reference to list of tags to find, in which case the list will
--     be updated with the tags found in the proper case and in the specified order.
--   - can pass reference to hash specifying options
--   - returned tag values may be scalar references indicating binary data
--   - see ClearOptions() below for a list of options and their default values
-- Examples:
--   use Image::ExifTool 'ImageInfo';
--   my $info = ImageInfo($file, 'DateTimeOriginal', 'ImageSize');
--    - or -
--   my $et = Image::ExifTool->new;
--   my $info = $et->ImageInfo($file, \@tagList, {Sort=>'Group0'} );
-- (called as a method, `et:ImageInfo(...)`, or as a function,
--  `lexiftool.ImageInfo(file, ...)`, as upstream)
function ExifTool.ImageInfo(...)
    -- get our ExifTool object ($self) or create one if necessary
    local self
    local args = table.pack(...)    -- (@_)
    if perl.ref(args[1]) ~= '' and getmetatable(args[1]) == ExifTool then
        self = args[1]
        args = table.pack(select(2, ...))   -- (shift)
    else
        self = ExifTool:new()
    end
    local saveOptions = { }         -- save original options
    for k, v in pairs(self.OPTIONS) do saveOptions[k] = v end

    -- initialize file information
    self.FILENAME, self.RAF = nil, nil

    self:ParseArguments(table.unpack(args, 1, args.n))  -- parse our function arguments
    self:ExtractInfo(nil)             -- extract meta information from image
    local info = self:GetInfo(nil)    -- get requested information

    self.OPTIONS = saveOptions        -- restore original options

    return info   -- return requested information
end

-- Set alternate file for extracting information (upstream Writer.pl
-- SetAlternateFile). Same aliasing rationale as ExifTool:SetNewValue above.
-- Inputs: 0) ExifTool ref, 1) family 8 group name ("File#"), 2) file name
-- Returns: 1 on success, or 0 on invalid group name
function ExifTool:SetAlternateFile(g8, file)
    return ExifTool.DoAutoLoad('Image::ExifTool::SetAlternateFile', self, g8, file)
end

--------------------------------------------------------------------------------
-- Get/set ExifTool options
-- Inputs: 0) ExifTool object reference,
--         1) Parameter name (case insensitive), 2) Value to set the option
--         3-N) More parameter/value pairs
-- Returns: original value of last option specified
function ExifTool:Options(...)
    -- upstream: `while (@_) { my $param = shift; ...; last unless @_; my
    -- $newVal = shift; ...}` -- pops name/value pairs off the argument list
    -- until it runs out, stopping *without* setting only when a trailing
    -- name has no paired value. Consuming pairs purely by count (not by
    -- testing the value for nil/falsy) matters: `Options('List', nil,
    -- 'Composite', 0)` must still reach and set 'Composite' even though
    -- the 'List' value is nil.
    local args = { ... }
    local n = select('#', ...)
    local oldVal
    local i = 1
    while i <= n do
        local param = args[i]
        if param == nil then break end
        local plus
        -- fix parameter case if necessary
        -- (`exists $$options{$param}`: every available option is a key of
        --  the Perl hash even while undef, a Lua table has no nil-valued
        --  keys, so the option list stands in for those; a non-string
        --  name -- Perl would stringify a reference -- can match no option
        --  and is left as it is)
        if type(param) == 'string' and self.OPTIONS[param] == nil and not optionExists[param] then
            plus = perl.isMatch(param, [[\+$]])
            param = perl.subst(param, [[\+$]], '')
            local fixed
            if param:find('^[A-Za-z0-9_]+$') then
                -- plain name: the available options by lower case, then the
                -- other keys of OPTIONS (set by the caller, not available)
                local lcParam = lc(param)
                if not optionLc then
                    optionLc = { }
                    for _, o in ipairs(availableOptions) do optionLc[lc(o[1])] = o[1] end
                end
                fixed = optionLc[lcParam]
                if not fixed then
                    for k in pairs(self.OPTIONS) do
                        if not optionExists[k] and type(k) == 'string' and lc(k) == lcParam then
                            fixed = k
                            break
                        end
                    end
                end
            else
                for _, o in ipairs(availableOptions) do
                    if perl.isMatchDyn(o[1], '(?i)^' .. param .. '$') then fixed = o[1] break end
                end
                if not fixed then
                    for k in pairs(self.OPTIONS) do
                        if perl.isMatchDyn(k, '(?i)^' .. param .. '$') then fixed = k break end
                    end
                end
            end
            if fixed then
                param = fixed
            else
                param = perl.subst(param, [[(?i)^Group(\d*)$]], 'Group$1')
            end
        end
        oldVal = self.OPTIONS[param]
        if type(oldVal) == 'table' and (param == 'Compact' or param == 'XMPShorthand') then
            -- get previous Compact/XMPShorthand setting
            oldVal = oldVal[param]
        end
        if i + 1 > n then break end -- get-only: no value given for this param
        local newVal = args[i + 1]
        if param == 'Lang' then
            -- allow this to be set to undef to select the default language
            if newVal == nil then newVal = 'en' end
            if newVal == 'en' then
                self.OPTIONS[param] = newVal
                self.CUR_LANG = nil
            -- make sure the language is available
            else
                local xlat = loadLang(newVal)
                if xlat and next(xlat) then
                    self.CUR_LANG = xlat
                    self.OPTIONS[param] = newVal
                end
            end -- else don't change Lang
        elseif param == 'Exclude' and newVal ~= nil then
            -- clone Exclude list and expand shortcuts
            local exclude
            if type(newVal) == 'table' then
                exclude = {}
                for j = 1, #newVal do exclude[j] = newVal[j] end
            else
                exclude = { newVal }
            end
            ExifTool.ExpandShortcuts(exclude, 1)  -- (also remove '#' suffix)
            self.OPTIONS[param] = exclude
        elseif param:find('^Charset') or param == 'IPTCCharset' then
            -- only allow valid character sets to be set
            if perlTruthy(newVal) then
                local charset = charsetName[lc(newVal)]
                if charset then
                    self.OPTIONS[param] = charset
                    -- maintain backward-compatibility with old IPTCCharset option
                    if param == 'IPTCCharset' then self.OPTIONS.CharsetIPTC = charset end
                else
                    -- (upstream: Perl warn(), which the exiftool script
                    --  catches with $SIG{'__WARN__'} -- exiftool:921)
                    print(io.stderr, 'Invalid Charset ' .. perl.str(newVal) .. '\n')
                end
            elseif param == 'CharsetEXIF' or param == 'CharsetFileName' or param == 'CharsetRIFF' then
                self.OPTIONS[param] = newVal    -- only these may be set to a false value
            elseif param == 'CharsetQuickTime' then
                self.OPTIONS[param] = 'MacRoman' -- QuickTime defaults to MacRoman
            else
                self.OPTIONS[param] = 'Latin'   -- all others default to Latin
            end
        elseif param == 'UserParam' then
            -- clear options if $newVal is undef
            if newVal == nil then
                self.OPTIONS[param] = {}
                goto continueOptionsLoop
            end
            local table_ = ExifTool.GetTagTable('lexiftool.ExifTool.UserParam')
            -- allow initialization of entire UserParam hash
            if type(newVal) == 'table' then
                local newParams = {}
                local names = {}
                for k in pairs(newVal) do names[#names + 1] = k end
                tsort(names)
                for _, k in ipairs(names) do
                    local lcTag = lc(k)
                    newParams[lcTag] = newVal[k]
                    table_[lcTag] = nil
                    ExifTool.AddTagToTable(table_, lcTag, k)
                end
                self.OPTIONS[param] = newParams
                goto continueOptionsLoop
            end
            local force, paramName
            -- set/reset single UserParam parameter
            local pn, nv = perl.matches(newVal, [[(?s)(.*?)=(.*)]])
            if pn then
                paramName = pn
                newVal = nv
                if perl.isMatch(paramName, [[\^$]]) then
                    paramName = perl.subst(paramName, [[\^$]], '')
                    force = 1
                end
                paramName = perl.tr(paramName, '-_a-zA-Z0-9#', '', 'dc')
                param = lc(paramName)
            else
                param = perl.tr(perl.lc(newVal), '-_a-zA-Z0-9#', '', 'dc')
                newVal = nil
            end
            table_[param] = nil
            oldVal = self.OPTIONS.UserParam[param]
            if newVal ~= nil then
                if #perl.str(newVal) > 0 or force then
                    self.OPTIONS.UserParam[param] = newVal
                    ExifTool.AddTagToTable(table_, param, paramName)
                else
                    self.OPTIONS.UserParam[param] = nil
                end
            end
            -- remove alternate version of tag
            if perl.isMatch(param, '#$') then param = perl.subst(param, '#$', '') else param = param .. '#' end
            table_[param] = nil
            self.OPTIONS.UserParam[param] = nil
        elseif param == 'RequestTags' then
            if newVal ~= nil then
                -- parse list from delimited string if necessary
                local reqList
                if type(newVal) == 'table' then
                    reqList = {}
                    for j = 1, #newVal do reqList[j] = newVal[j] end
                else
                    reqList = perl.findAll(newVal, [[[-\w?*:]+]])
                end
                ExifTool.ExpandShortcuts(reqList)
                -- add to existing list
                if not self.OPTIONS[param] then self.OPTIONS[param] = { } end
                for _, e in ipairs(reqList) do
                    if not perl.isMatch(e, [[^(.*:)?([-\w?*]*)#?$]]) then goto nextReq end
                    do
                        local grp, nm = perl.matches(e, [[^(.*:)?([-\w?*]*)#?$]])
                        local list = self.OPTIONS[param]
                        if perlTruthy(nm) then list[#list + 1] = lc(nm) end
                        if not grp then goto nextReq end
                        -- add requested groups with trailing colon
                        for _, g in ipairs(perl.split(':', grp)) do list[#list + 1] = lc(g) .. ':' end
                    end
                    ::nextReq::
                end
            else
                self.OPTIONS[param] = nil   -- clear the list
            end
        elseif param == 'IgnoreTags' or param == 'IgnoreGroups' then
            if newVal ~= nil then
                -- (`ref $newVal eq 'HASH'`: a table that is not a list)
                if type(newVal) == 'table' and newVal[1] == nil then
                    self.OPTIONS[param] = newVal
                    goto continueOptionsLoop
                end
                -- parse list from delimited string if necessary
                local ignoreList
                if type(newVal) == 'table' then
                    ignoreList = {}
                    for j = 1, #newVal do ignoreList[j] = newVal[j] end
                else
                    ignoreList = perl.findAll(newVal, [[[-\w?*:#]+]])
                end
                if param == 'IgnoreTags' then ExifTool.ExpandShortcuts(ignoreList) end
                -- add to existing tags/groups to ignore
                if not self.OPTIONS[param] then self.OPTIONS[param] = { } end
                for _, e in ipairs(ignoreList) do
                    local _, nm = perl.matches(e, [[^(.*:)?([-\w?*]+)#?$]])
                    if nm then self.OPTIONS[param][lc(nm)] = 1 end
                end
            else
                self.OPTIONS[param] = nil   -- clear the option
            end
        elseif param == 'ListJoin' then
            self.OPTIONS[param] = newVal
            -- set the old List and ListSep options for backward compatibility
            if newVal ~= nil then
                self.OPTIONS.List = 0
                self.OPTIONS.ListSep = newVal
            else
                self.OPTIONS.List = 1
                -- (ListSep must be defined)
            end
        elseif param == 'List' then
            self.OPTIONS[param] = newVal
            -- set the new ListJoin option for forward compatibility
            -- (`... and nil or ...` would always yield the right side in Lua)
            if perlTruthy(newVal) then
                self.OPTIONS.ListJoin = nil
            else
                self.OPTIONS.ListJoin = self.OPTIONS.ListSep
            end
        elseif param == 'Compact' or param == 'XMPShorthand' then
            -- set Compact and XMPShorthand options, preserving backward compatibility
            local compact = { }
            for _, p in ipairs({ 'Compact', 'XMPShorthand' }) do
                -- (allow setting from a HASH (undocumented)
                if type(newVal) == 'table' then
                    for k, v in pairs(newVal) do compact[k] = v end
                    goto nextP
                end
                do
                    local val
                    if param == p then val = newVal else val = (self.OPTIONS.Compact or { })[p] end
                    if val ~= nil then
                        local opt = (p == 'Compact') and compactOpt or xmpShorthandOpt
                        for _, v in ipairs(perl.findAll(perl.str(val), [[\w+]])) do
                            local set = opt[perl.lc(v)]
                            if not set then
                                print(io.stderr, 'Invalid ' .. p .. " setting '" .. v .. "'\n")
                                return oldVal
                            end
                            if type(set) ~= 'table' then
                                compact[set] = 1
                            else
                                for _, o in ipairs(set) do compact[o] = 1 end
                            end
                        end
                    end
                    compact[p] = val -- preserve most recent setting
                end
                ::nextP::
            end
            self.OPTIONS.Compact = compact
            self.OPTIONS.XMPShorthand = compact
        elseif param == 'NoWarning' then
            -- validate regular expression
            ExifTool.evalWarning = nil
            if newVal ~= nil then
                local oldWarn = perl.SIG.__WARN__     -- (local $SIG{'__WARN__'})
                perl.SIG.__WARN__ = ExifTool.SetWarning
                local ok, err = pcall(perl.isMatchDyn, param, newVal)
                if not ok then ExifTool.evalWarning = err end
                perl.SIG.__WARN__ = oldWarn
            end
            if ExifTool.evalWarning then
                perl.warn('NoWarning: ' .. ExifTool.CleanWarning() .. "\n")
                goto continueOptionsLoop
            end
            -- add to existing expression if specified
            if plus and oldVal ~= nil then
                if newVal ~= nil then newVal = oldVal .. '|' .. newVal else newVal = oldVal end
            end
            self.OPTIONS[param] = newVal
        elseif param == 'ImageHashType' then
            if newVal == nil then
                perl.warn("Can't set " .. param .. " to undef\n")
            elseif perl.isMatch(newVal, [[(?i)^(MD5|SHA256|SHA512)$]]) then
                self.OPTIONS[param] = perl.uc(newVal)
            else
                perl.warn('Invalid ' .. param .. " setting '" .. perl.str(newVal) .. "'\n")
            end
        elseif param == 'StructFormat' then
            if newVal ~= nil then
                if not perl.isMatch(newVal, [[(?i)^(JSON|JSONQ)$]]) then
                    perl.warn('Invalid ' .. param .. " setting '" .. perl.str(newVal) .. "'\n")
                    goto continueOptionsLoop
                end
                newVal = perl.uc(newVal)
            end
            self.OPTIONS[param] = newVal
        elseif param == 'ByteUnit' then
            if newVal ~= nil then
                -- (allow "Metric" or "SI" for SI, and "IT" or "Binary" for Binary)
                local goodVal = (perl.isMatch(newVal, [[(?i)^S|M]]) and 'SI' or
                                (perl.isMatch(newVal, [[(?i)^I|B]]) and 'Binary' or nil))
                if not goodVal then
                    perl.warn('Invalid ' .. param .. " setting '" .. perl.str(newVal) .. "'\n")
                    goto continueOptionsLoop
                end
                self.OPTIONS[param] = goodVal
            else
                perl.warn("Can't set " .. param .. " to undef\n")
            end
        elseif param == 'Plot' then
            -- add to existing plot settings
            if oldVal ~= nil and newVal ~= nil then newVal = perl.str(oldVal) .. ',' .. perl.str(newVal) end
            self.OPTIONS[param] = newVal
        elseif param == 'KeepUTCTime' or param == 'SystemTimeRes' then
            self.OPTIONS[param] = newVal
            ExifTool.static_vars[param] = newVal
        elseif type(param) == 'string' and lc(param) == 'geodir' then
            -- ($Image::ExifTool::Geolocation::geoDir: the package variable
            --  is the field of the module table, which exists once loaded)
            require('lexiftool.Geolocation').geoDir = newVal
        else
            if param == 'Escape' then
                -- set ESCAPE_PROC
                if newVal ~= nil and newVal == 'XML' then
                    self.ESCAPE_PROC = require('lexiftool.XMP').EscapeXML
                elseif newVal ~= nil and newVal == 'HTML' then
                    self.ESCAPE_PROC = require('lexiftool.HTML').EscapeHTML
                else
                    self.ESCAPE_PROC = nil
                end
                -- must forget saved values since they depend on Escape method
                self.BOTH = { }
            elseif param == 'GlobalTimeShift' then
                self.GLOBAL_TIME_OFFSET = nil  -- reset our calculated offset
            elseif param == 'TimeZone' and newVal ~= nil and perl.length(newVal) > 0 then
                -- (port: upstream writes $ENV{TZ} = $newVal and calls tzset
                --  (ExifTool.pm:2669-2677), which changes the time zone of
                --  the whole process for good and that of every other
                --  ExifTool object with it; here the zone is this object's
                --  own -- read from the value as the C library's tzset
                --  reads $ENV{TZ} -- and the environment and the process's
                --  time zone stay as they are, see doc/differences.md)
                if perl.osname() == 'MSWin32' then
                    if perl.evalRequire('Time::Piece') then
                        perl.setObjectTimeZone(self, newVal)    -- Time::Piece::_tzset()
                    else
                        perl.warn("Install Time::Piece to set time zone in Windows\n")
                    end
                else
                    perl.setObjectTimeZone(self, newVal)        -- require POSIX; POSIX::tzset()
                end
            elseif param == 'Validate' then
                -- load Validate module if Validate option enabled
                if perlTruthy(newVal) then require('lexiftool.Validate') end
            end
            self.OPTIONS[param] = newVal
        end
        ::continueOptionsLoop::
        i = i + 2
    end
    return oldVal
end

--------------------------------------------------------------------------------
-- ClearOptions - set options to default values
-- Inputs: 0) ExifTool object reference
function ExifTool:ClearOptions()
    local opts = { }  -- clear all options
    self.OPTIONS = opts

    -- load default options
    for _, o in ipairs(availableOptions) do opts[o[1]] = o[2] end

    -- enable WindowsLongPath if Win32::API is available
    -- (the port has the wide path handling natively in lexiftool.sys)
    if perl.osname() == 'MSWin32' then opts.WindowsLongPath = 1 end

    -- keep necessary member variables in sync with options
    self.CUR_LANG = nil
    self.ESCAPE_PROC = nil

    -- load user-defined default options
    if ExifTool.UserDefinedOptions and next(ExifTool.UserDefinedOptions) then
        for _, k in ipairs(perl.keys(ExifTool.UserDefinedOptions)) do
            self:Options(k, ExifTool.UserDefinedOptions[k])
        end
    end
end

--------------------------------------------------------------------------------
-- File extraction
--------------------------------------------------------------------------------
-- (port helper: upstream's `push @fileTypeList, grep(!/^($pat)$/,
--  @fileTypes)` with `$pat = join '|', @fileTypeList` in ExtractInfo.  When
--  every entry of @fileTypeList is a plain word ([0-9A-Za-z_]+, as all file types
--  are), /^($pat)$/ is true for exactly those strings that equal an entry,
--  or equal one followed by a final newline (Perl's `$`), so a set lookup
--  gives the same list -- ~90 dynamic patterns per file through the facade
--  were ~9 ms of the 185 test images.  Any other entry, or a type that is
--  not a string, takes the upstream match.)
local function appendOtherFileTypes(fileTypeList)
    local seen = { }
    for _, f in ipairs(fileTypeList) do
        if type(f) ~= 'string' or not f:find('^[0-9A-Za-z_]+$') then seen = nil; break end
        seen[f] = true
    end
    local pat = perl.join('|', fileTypeList)
    for _, t in ipairs(fileTypes) do
        local match
        if seen and type(t) == 'string' then
            match = seen[t] or (t:byte(-1) == 10 and seen[t:sub(1, -2)])
        else
            match = perl.isMatchDyn(t, '^(' .. pat .. ')$')
        end
        if not match then perl.push(fileTypeList, t) end
    end
end
ExifTool._appendOtherFileTypes = appendOtherFileTypes   -- (test hook)

--------------------------------------------------------------------------------
-- Extract meta information from image
-- Inputs: 0) ExifTool object reference
--         1-N) Same as ImageInfo()
-- Returns: 1 if this was a valid image, 0 otherwise
-- Notes: pass an undefined value to avoid parsing arguments
-- Internal 'ReEntry' option allows this routine to be called recursively
function ExifTool:ExtractInfo(...)
    local options = self.OPTIONS      -- pointer to current options
    local fast = perlTruthy(options.FastScan) and options.FastScan or 0
    -- (an undef lookup is autovivified by the reads below)
    local req = self.REQ_TAG_LOOKUP or { }
    local reqAll = perlTruthy(options.RequestAll) and options.RequestAll or 0
    local saveOptions, reEntry, rsize, zid, type_, startTime, saveOrder, isDir, i
    local arg0, arg1 = ...      -- ($_[0], $_[1])

    -- check for internal ReEntry option to allow recursive calls to ExtractInfo
    if perl.ref(arg1) == 'HASH' and perlTruthy(arg1.ReEntry) and
       (perl.ref(arg0) == 'SCALAR' or perl.ref(arg0) == 'GLOB')
    then
        -- save necessary members for restoring later
        reEntry = {
            RAF       = self.RAF,
            PROCESSED = self.PROCESSED,
            EXIF_DATA = self.EXIF_DATA,
            EXIF_POS  = self.EXIF_POS,
            FILE_TYPE = self.FILE_TYPE,
        }
        saveOrder = ExifTool.GetByteOrder()
        self.RAF = RandomAccess:new(arg0)
        self.PROCESSED = { }
        self.EXIF_DATA = nil
        self.EXIF_POS = nil
    else
        if arg0 ~= nil or perlTruthy(options.HtmlDump) or req.validate then
            saveOptions = { }       -- save original options
            for k, v in pairs(options) do saveOptions[k] = v end

            -- require duplicates for html dump
            if perlTruthy(options.HtmlDump) then self:Options('Duplicates', 1) end
            -- enable Validate option if Validate tag is requested
            if req.validate then self:Options('Validate', 1) end
            if arg0 ~= nil then
                -- only initialize filename if called with arguments
                self.FILENAME = nil     -- name of file (or '' if we didn't open it)
                self.RAF = nil          -- RandomAccess object reference

                self:ParseArguments(...)  -- initialize from our arguments
            end
        end
        -- ignore all tags and set ExtractEmbedded if outputting CSV directly
        if perlTruthy(self:Options('PrintCSV')) then
            self.OPTIONS.IgnoreTags = { all = 1 }
            self:Options('ExtractEmbedded', 1)
        end
        -- initialize ExifTool object members
        self:Init()
        self.InExtract = 1  -- set flag indicating we are inside ExtractInfo

        self.MAKER_NOTE_FIXUP = nil         -- fixup information for extracted maker notes
        self.MAKER_NOTE_BYTE_ORDER = nil

        -- return our version number
        self:FoundTag('ExifToolVersion', VERSION .. RELEASE)
        if req.now or perlTruthy(reqAll) then self:FoundTag('Now', self:TimeNow()) end
        if req.newguid or perlTruthy(reqAll) then self:FoundTag('NewGUID', ExifTool.NewGUID()) end
        if req.newuuid or perlTruthy(reqAll) then self:FoundTag('NewUUID', ExifTool.NewUUID()) end
        -- generate sequence number if necessary
        if req.filesequence or perlTruthy(reqAll) then self:FoundTag('FileSequence', self.FILE_SEQUENCE) end

        if req.processingtime or perlTruthy(reqAll) then
            local ok, HiRes = perl.evalRequire('Time::HiRes')
            if ok then startTime = HiRes.gettimeofday() end
            if not startTime and req.processingtime then
                self:Warn('Install Time::HiRes to generate ProcessingTime')
            end
        end

        -- create Hash object if ImageDataHash is requested
        -- (rawget: the member shares its name with the ImageDataHash method;
        --  it is stored through ExifTool.ImageDataHashMember for that reason)
        if req.imagedatahash and not rawget(self, 'ImageDataHash') then
            local imageHashType = self:Options('ImageHashType')
            local isSHA, bits = perl.isMatch(imageHashType, [[(?i)^SHA(256|512)$]])
            if isSHA then
                if ExifTool.hasSHA256(self) then
                    self.ImageDataHash = ExifTool.ImageDataHashMember(ExifTool.DigestSHA(bits))
                else
                    self:Warn('Install Digest::SHA to calculate image data SHA' .. bits)
                end
            elseif ExifTool.hasMD5(self) then
                self.ImageDataHash = ExifTool.ImageDataHashMember(ExifTool.DigestMD5())
            else
                self:Warn('Install Digest::MD5 to calculate image data MD5')
            end
        end
        self.FILE_SEQUENCE = self.FILE_SEQUENCE + 1    -- count files read
    end

    local filename = self.FILENAME    -- image file name ('' if already open)
    local raf = self.RAF              -- RandomAccess object

    -- (local *EXIFTOOL_FILE: the glob Open fills; Perl closes the file through
    --  the reference count when the local glob goes out of scope at the end
    --  of this sub, the port closes it there explicitly)
    local EXIFTOOL_FILE = { }

    local realname = filename
    if not raf then
        -- save file name
        if filename ~= nil and filename ~= '' then
            if filename ~= '-' then
                -- extract file name from pipe if necessary
                if perl.isMatch(realname, [[\|$]]) then realname = perl.subst(realname, [[(?s)^.*?"(.*?)".*]], '$1') end
                local dir, name = ExifTool.SplitFileName(realname)
                self:FoundTag('FileName', name)
                if req.basename or
                   (perlTruthy(reqAll) and not (self.EXCL_TAG_LOOKUP or { }).basename)
                then
                    self:FoundTag('BaseName', perl.matches(name, [[(.*)\.]]) or name)
                end
                if dir ~= nil and perl.length(dir) > 0 then self:FoundTag('Directory', dir) end
                if req.filepath or
                   (perlTruthy(reqAll) and not (self.EXCL_TAG_LOOKUP or { }).filepath)
                then
                    local path
                    local oldWarn = perl.SIG.__WARN__     -- (local $SIG{'__WARN__'})
                    perl.SIG.__WARN__ = ExifTool.SetWarning
                    if perl.osname() == 'MSWin32' and perlTruthy(options.WindowsLongPath) then
                        path = self:WindowsLongPath(filename)
                    elseif perl.evalRequire('Cwd') then
                        path = perl.abs_path(filename)
                    end
                    if path ~= nil then
                        if perl.osname() == 'MSWin32' then path = perl.tr(path, [[\\]], '/') end -- return forward slashes
                        self:FoundTag('FilePath', path)
                    elseif req.filepath then
                        self:Warn('The Perl Cwd module must be installed to use FilePath')
                    end
                    perl.SIG.__WARN__ = oldWarn
                end
                -- get size of resource fork on Mac OS
                if perl.osname() == 'darwin' and not self.IN_RESOURCE then rsize = perl.filetest('s', filename .. '/..namedfork/rsrc') end
                -- check to see if Zone.Identifier file exists in Windows
                -- (Win32API::File is lexiftool.sys here)
                if perl.osname() == 'MSWin32' then
                    local wattr, wide
                    local zfile = filename .. ':Zone.Identifier'
                    wide, zfile = self:EncodeFileName(zfile)
                    if perlTruthy(wide) then
                        wattr = sys.get_file_attributes(zfile)
                    else
                        -- (GetFileAttributes: the same lexiftool.sys call,
                        --  which widens the name itself)
                        wattr = sys.get_file_attributes(zfile)
                    end
                    if wattr ~= nil then zid = 1 end    -- (nil: INVALID_FILE_ATTRIBUTES)
                end
            end
            -- open the file
            if self:Open(EXIFTOOL_FILE, filename) then
                -- create random access file object
                raf = RandomAccess:new(EXIFTOOL_FILE.IO)
                -- patch to force pipe to be buffered because seek returns success
                -- in Windows cmd shell pipe even though it really failed
                if filename == '-' or perl.isMatch(filename, [[\|$]]) then raf.TESTED = -1 end
                self.RAF = raf
            elseif self:IsDirectory(filename) then
                isDir = 1
            else
                self:Error('Error opening file')
                -- continue to process alt files if necessary
                if self.ALT_EXIFTOOL then self:DoneExtract() end
            end
        else
            self:Error('No file specified')
        end
    end

    while raf or isDir do -- luacheck: ignore 512
        local stat, plainFile
        if reEntry then -- luacheck: ignore 542
            -- we already set these tags
        elseif not raf then
            stat = perl.stat(filename)
        elseif not raf.FILE_PT then
            -- get file size from image in memory
            self:FoundTag('FileSize', perl.length(raf.BUFF_PT))
        elseif perl.filetest('f', raf.FILE_PT) then
            -- get file tags if this is a plain file
            stat = perl.stat(raf.FILE_PT)
            plainFile = 1
            -- hack to patch Windows daylight savings time bug
            if perl.osname() == 'MSWin32' then stat.atime, stat.mtime, stat.ctime = self:GetFileTime(raf.FILE_PT) end
        else
            -- (note that Windows directories will still show the
            --  daylight savings time bug -- should fix this sometime)
            stat = perl.stat(raf.FILE_PT)
            if stat and perl.filetest('p', raf.FILE_PT) then stat.size = nil end  -- (pipe buffer size isn't useful)
        end
        -- (@stat: perl.stat's table of named fields, { } for an empty list)
        stat = stat or { }
        local fileSize = stat.size
        if stat.size ~= nil then self:FoundTag('FileSize', stat.size) end
        if perlTruthy(rsize) then self:FoundTag('ResourceForkSize', rsize) end
        if zid then self:FoundTag('ZoneIdentifier', 'Exists') end
        if stat.mtime ~= nil then self:FoundTag('FileModifyDate', stat.mtime) end
        if stat.atime ~= nil then self:FoundTag('FileAccessDate', stat.atime) end
        local cTag = perl.osname() == 'MSWin32' and 'FileCreateDate' or 'FileInodeChangeDate'
        if stat.ctime ~= nil then self:FoundTag(cTag, stat.ctime) end
        -- (File::StatX is lexiftool.sys here: statx/fstatx natively on Linux)
        if perl.osname() == 'linux' and next(stat) ~= nil and sys.get_btime then
            local btime
            if raf then
                btime = sys.get_btime(raf.FILE_PT)     -- (File::StatX::fstatx)
            else
                btime = sys.get_btime(filename)        -- (File::StatX::statx)
            end
            if btime then self:FoundTag('FileCreateDate', btime) end
        end
        if stat.modeNum ~= nil then self:FoundTag('FilePermissions', stat.modeNum) end
        -- extract more system info if SystemTags option is set
        if next(stat) ~= nil then
            -- ($sys: sys is lexiftool.sys here)
            local sys_ = perlTruthy(options.SystemTags) or (perlTruthy(reqAll) and options.SystemTags == nil)
            if sys_ or req.fileattributes then
                local attr = { stat.modeNum & 0xf000, stat.modeNum & 0x0e00 }
                -- add Windows file attributes if available
                if perl.osname() == 'MSWin32' and filename ~= nil and filename ~= '' and filename ~= '-' then
                    -- (Win32API::File is lexiftool.sys here)
                    local wattr, wide
                    local file = filename -- luacheck: ignore 422
                    wide, file = self:EncodeFileName(file)
                    if perlTruthy(wide) then
                        wattr = sys.get_file_attributes(file)
                    else
                        -- (GetFileAttributes: the same lexiftool.sys call,
                        --  which widens the name itself)
                        wattr = sys.get_file_attributes(file)
                    end
                    if wattr ~= nil and wattr ~= 0xffffffff then perl.push(attr, wattr) end
                end
                self:FoundTag('FileAttributes', perl.join(' ', attr))
            end
            if sys_ or req.filedevicenumber then self:FoundTag('FileDeviceNumber', stat.dev) end
            if sys_ or req.fileinodenumber then self:FoundTag('FileInodeNumber', stat.ino) end
            if sys_ or req.filehardlinks then self:FoundTag('FileHardLinks', stat.nlink) end
            if sys_ or req.fileuserid then self:FoundTag('FileUserID', stat.uid) end
            if sys_ or req.filegroupid then self:FoundTag('FileGroupID', stat.gid) end
            if sys_ or req.filedeviceid then self:FoundTag('FileDeviceID', stat.rdev) end
            if sys_ or req.fileblocksize then self:FoundTag('FileBlockSize', stat.blksize) end
            if sys_ or req.fileblockcount then self:FoundTag('FileBlockCount', stat.blocks) end
        end
        -- extract MDItem tags if requested (only on plain files)
        if perl.osname() == 'darwin' and filename ~= nil and filename ~= '' and fileSize ~= nil then
            local reqMacOS = (perl.num(reqAll) > 1 or req['macos:'])
            local crDate = (reqMacOS or req.filecreatedate)
            local mdItem = (reqMacOS or perlTruthy(options.MDItemTags) or #perl.grep('^mditem', perl.keys(req)) > 0)
            local xattr  = (reqMacOS or perlTruthy(options.XAttrTags)  or #perl.grep('^xattr',  perl.keys(req)) > 0)
            if crDate or mdItem or xattr then
                local MacOS = require('lexiftool.MacOS')
                if crDate then MacOS.GetFileCreateDate(self, filename) end
                if mdItem and plainFile then MacOS.ExtractMDItemTags(self, filename) end
                if xattr then MacOS.ExtractXAttrTags(self, filename) end
            end
        end
        -- do whatever else we can with directories, then return
        if isDir or (stat.modeNum ~= nil and (stat.modeNum & 0xf000) == 0x4000) then    -- (0170000, 0040000)
            self:FoundTag('FileType', 'DIR')
            self:FoundTag('FileTypeExtension', '')
            self:DoneExtract()
            if raf then raf:Close() end
            if saveOptions then self.OPTIONS = saveOptions end
            if not reEntry then self.InExtract = nil end
            -- (end of the scope of *EXIFTOOL_FILE: already closed above)
            return 1
        end
        -- get list of file types to check
        local tiffType, recognizedExt
        local noMagic = { }
        local ext = ExifTool.GetFileExtension(realname)
        self.FILE_EXT = ext
        -- set $recognizedExt if this file type is recognized by extension only
        if ext ~= nil and magicNumber[ext] == nil and
                          moduleName[ext] ~= nil and not perlTruthy(moduleName[ext]) then
            recognizedExt = ext
        end
        local fileTypeList = ExifTool.GetFileTypeList(realname)
        if perl.num(fast) >= 4 then
            if #fileTypeList > 0 then
                type_ = perl.shift(fileTypeList)
                self.FILE_TYPE = type_
                self:SetFileType(self.FILE_TYPE)
            else
                self:Error('Unknown file type')
            end
            self:DoneExtract()
            break   -- don't read the file
        end
        if #fileTypeList > 0 then
            -- add remaining types to end of list so we test them all
            -- my $pat = join '|', @fileTypeList;
            -- push @fileTypeList, grep(!/^($pat)$/, @fileTypes);
            appendOtherFileTypes(fileTypeList)
            tiffType = self.FILE_EXT
            if perl.num(fast) ~= 3 then
                noMagic.MXF = 1 -- don't do magic number test on MXF or DV files
                noMagic.DV = 1
            end
        else
            -- scan through all recognized file types
            fileTypeList = { table.unpack(fileTypes) }
            tiffType = 'TIFF'
        end
        perl.push(fileTypeList, '') -- end of list marker
        -- initialize the input file for seeking in binary data
        raf:BinMode()   -- set binary mode before we start reading
        local pos = raf:Tell() -- get file position so we can rewind
        -- loop through list of file types to test
        local buff, err
        local dirInfo = { RAF = raf, Base = pos, TestBuff = nil }   -- (TestBuff: \$buff, set below)
        -- read start of file for testing
        local nRead
        nRead, buff = raf:Read(ExifTool.testLen)
        if perlTruthy(nRead) then
            if not raf:Seek(pos, 0) then err = 'Error seeking in file' end
        else
            err = raf.ERROR
            buff = ''
        end
        dirInfo.TestBuff = buff     -- (the buffer is not changed while the loop runs)
        while not err do
            local unkHeader
            type_ = perl.shift(fileTypeList)
            if perlTruthy(type_) then
                if perlTruthy(magicNumber[type_]) then
                    -- do quick test for this file type to avoid loading module unnecessarily
                    -- (isMatch: in some patterns the first group can stay unset; they
                    --  come from the fixed %magicNumber, so the cached form)
                    if not perl.isMatch(buff, '(?s)^' .. magicNumber[type_]) and not noMagic[type_] then goto continue end
                else
                    -- keep checking for other types if we recognize this file only by extension
                    if moduleName[type_] ~= nil and not perlTruthy(moduleName[type_]) then goto continue end
                    if perl.num(fast) > 2 then goto continue end -- keep checking if we aren't processing the file
                end
                if weakMagic[type_] and recognizedExt ~= nil then goto continue end
            elseif type_ == nil then
                break
            elseif perlTruthy(recognizedExt) then
                type_ = recognizedExt -- set type from recognized file extension only
            else
                -- last ditch effort to scan past unknown header for JPEG/TIFF
                local m1, mpos = perl.matches(buff, [[(\xff\xd8\xff|MM\0\x2a|II\x2a\0)]])
                if m1 == nil then goto continue end
                type_ = (m1 == "\xff\xd8\xff") and 'JPEG' or 'TIFF'
                local skip = mpos - perl.length(m1)    -- (pos($buff) - length($1))
                dirInfo.Base = pos + skip
                if not raf:Seek(pos + skip, 0) then err = 'Error seeking in file' break end
                self:Warn('Processing ' .. type_ .. '-like data after unknown ' .. skip .. '-byte header')
                if not perlTruthy(self.DOC_NUM) then unkHeader = 1 end
            end
            do
                -- save file type in member variable
                self.FILE_TYPE = type_
                dirInfo.Parent = (type_ == 'TIFF') and tiffType or type_
                -- don't process the file when FastScan > 2
                if perl.num(fast) > 2 and not processType[type_] then
                    if not (weakMagic[type_] and (not perlTruthy(ext) or ext ~= type_)) then
                        self:SetFileType(dirInfo.Parent)
                    end
                    break
                end
                local module = moduleName[type_]
                if module == nil then module = type_ end
                local func = 'Process' .. type_

                -- load module if necessary
                if perlTruthy(module) then
                    func = require('lexiftool.' .. module)[func]
                elseif perl.str(module) == '0' then
                    self:SetFileType()
                    self:Warn('Unsupported file type')
                    break
                end
                perl.push(self.PATH, type_)    -- save file type in metadata PATH

                -- process the file
                -- (no strict 'refs': a name without a module is a sub of this file)
                if type(func) == 'string' then func = ExifTool[func] end
                local result = func(self, dirInfo)

                perl.pop(self.PATH)

                if perlTruthy(result) then  -- all done if successful
                    if unkHeader then
                        self:DeleteTag('FileType')
                        self:DeleteTag('FileTypeExtension')
                        self:DeleteTag('MIMEType')
                        self:VPrint(0, "Reset file type due to unknown header\n")
                    end
                    break
                end
                -- seek back to try again from the same position in the file
                if not raf:Seek(pos, 0) then err = 'Error seeking in file' end
            end
            ::continue::
        end
        if not err and type_ == nil and not perlTruthy(self.DOC_NUM) then
            -- if we were given a single image with a known type there
            -- must be a format error since we couldn't read it, otherwise
            -- it is likely we don't support images of this type
            local fileType = ExifTool.GetFileType(realname) or ''
            if perl.length(buff) == 0 then
                err = 'File is empty'
            else
                local ch = substr(buff, 0, 1)
                if perl.length(buff) < 16 or perl.isMatchDyn(buff, '[^' .. perl.quotemeta(ch) .. ']') then
                    if fileType == 'RAW' then
                        err = 'Unsupported RAW file type'
                    elseif perlTruthy(fileType) then
                        err = 'File format error'
                    else
                        err = 'Unknown file type'
                    end
                else
                    -- provide some insight into the content of some corrupted files
                    if perlTruthy(self.OPTIONS.FastScan) then
                        err = 'File header is all'
                    else
                        local num = 0
                        while true do
                            local n
                            n, buff = raf:Read(65536)
                            if not perlTruthy(n) then num = nil break end
                            local _, mpos = perl.matchesDyn(buff, '[^' .. perl.quotemeta(ch) .. ']')
                            if mpos then num = num + mpos - 1 break end    -- (pos($buff) - 1)
                            num = num + perl.length(buff)
                        end
                        if perlTruthy(num) then
                            err = 'First ' .. ExifTool.ConvertFileSize(num) .. ' of file is'
                        else
                            err = 'Entire file is'
                        end
                    end
                    if ch == "\0" then
                        err = err .. ' binary zeros'
                    elseif ch == ' ' then
                        err = err .. ' ASCII spaces'
                    elseif perl.isMatch(ch, '[a-zA-Z0-9]') then
                        err = err .. " ASCII '" .. ch .. "' characters"
                    else
                        err = err .. sprintf(" binary 0x%.2x's", perl.ord(ch))
                    end
                end
            end
        end
        if err then
            self:Error(err)
        elseif perlTruthy(self:Options('ScanForXMP')) and (type_ == nil or
            (not perlTruthy(fast) and not perlTruthy(self.FoundXMP)))
        then
            -- scan for XMP
            raf:Seek(pos, 0)
            local XMP = require('lexiftool.XMP')
            if perlTruthy(XMP.ScanForXMP(self, raf)) then type_ = '' end
        end
        -- extract binary EXIF data block only if requested
        if self.EXIF_DATA ~= nil and perl.length(self.EXIF_DATA) > 16 and
            (req.exif or
            -- (not extracted normally, so check TAGS_FROM_FILE)
            (perlTruthy(self.TAGS_FROM_FILE) and not (self.EXCL_TAG_LOOKUP or { }).exif))
        then
            self:FoundTag('EXIF', self.EXIF_DATA)
        end
        if not reEntry then
            self.PATH = { }     -- reset PATH
            self:DoneExtract()
            -- do our HTML dump if requested
            if self.HTML_DUMP then
                raf:Seek(0, 2)  -- seek to end of file
                self.HTML_DUMP:FinishTiffDump(self, raf:Tell())
                local pos_ = options.HtmlDumpBase
                if pos_ == nil then pos_ = perlTruthy(self.FIRST_EXIF_POS) and self.FIRST_EXIF_POS or 0 end
                local dataPt = self.EXIF_DATA   -- (\$$self{EXIF_DATA}, or undef)
                if self.EXIF_POS ~= nil and perl.num(pos_, '!=') ~= self.EXIF_POS then dataPt = nil end
                if self.ExtendedEXIF then dataPt = nil end -- can't use EXIF block if not contiguous
                local success = self.HTML_DUMP:Print(raf, dataPt, pos_,
                    options.TextOut, options.HtmlDump,
                    perlTruthy(self.FILENAME) and ('HTML Dump (' .. self.FILENAME .. ')') or 'HTML Dump')
                if success < 0 then self:Warn('Error reading ' .. perl.str(self.HTML_DUMP.ERROR)) end
            end
        end
        if perlTruthy(filename) then
            raf:Close()     -- close the file if we opened it
            -- process the resource fork as an embedded file on Mac filesystems
            if perlTruthy(rsize) and perlTruthy(options.ExtractEmbedded) then
                local RESOURCE_FILE = { }   -- (local *RESOURCE_FILE)
                if self:Open(RESOURCE_FILE, filename .. '/..namedfork/rsrc') then
                    self.DOC_NUM = self.DOC_COUNT + 1
                    self.IN_RESOURCE = 1
                    self:ExtractInfo(RESOURCE_FILE.IO, { ReEntry = 1 })
                    -- (the ReEntry call has closed it already: Perl's close
                    --  of a closed handle returns false, Lua's raises)
                    if io.type(RESOURCE_FILE.IO) == 'file' then RESOURCE_FILE.IO:close() end
                    self.IN_RESOURCE = nil
                else
                    self:Warn('Error opening resource fork')
                end
            end
        end
        break   -- (loop was a cheap "goto")
    end

    -- Note: This should be the only tag generated after BuildCompositeTags,
    -- and as such it can't be used in user-defined Composite tags
    if startTime then
        self:FoundTag('ProcessingTime', select(2, perl.evalRequire('Time::HiRes')).tv_interval(startTime))
    end

    -- add numbers to warnings with multiple occurrences
    if next(self.WAS_WARNED) ~= nil then
        local tag, val = 'Warning', self.VALUE
        i = 1
        while perlTruthy(val[tag]) do
            local n = self.WAS_WARNED[val[tag]]
            if n and n > 1 then val[tag] = val[tag] .. ' [x' .. n .. ']' end
            tag = 'Warning (' .. i .. ')'
            i = i + 1
        end
    end
    -- restore original options
    if saveOptions then self.OPTIONS = saveOptions end

    if reEntry then
        -- restore necessary members when exiting re-entrant code
        -- (keys %$reEntry: a Lua table holds no undef member, so the names)
        for _, k in ipairs({ 'RAF', 'PROCESSED', 'EXIF_DATA', 'EXIF_POS', 'FILE_TYPE' }) do self[k] = reEntry[k] end
        ExifTool.SetByteOrder(saveOrder)
    else
        -- call cleanup routines if necessary
        if self.Cleanup then
            for _, sub in ipairs(self.Cleanup) do sub(self) end
            self.Cleanup = nil
        end
        self.InExtract = nil
    end

    -- (end of the scope of *EXIFTOOL_FILE: Perl closes the file it opened
    --  here through the reference count -- after `last` with FastScan >= 4
    --  too, where $raf->Close() is skipped; an already closed handle stays
    --  as it is, a handle the caller passed in is not ours to close)
    if io.type(EXIFTOOL_FILE.IO) == 'file' and EXIFTOOL_FILE.IO ~= io.stdin then EXIFTOOL_FILE.IO:close() end

    -- ($type may be undef without an Error when processing sub-documents)
    if type_ == nil or self.VALUE.Error ~= nil then return 0 end
    return 1
end

--------------------------------------------------------------------------------
-- Get hash of extracted meta information
-- Inputs: 0) ExifTool object reference
--         1-N) options hash reference, tag list reference or tag names
-- Returns: Reference to information hash
-- Notes: - pass an undefined value to avoid parsing arguments
--        - If groups are specified, first groups take precedence if duplicate
--          tags found but Duplicates option not set.
--        - tag names may end in '#' to extract ValueConv value
-- (Lua can tell `GetInfo()` from `GetInfo(nil)` only by the argument count,
--  which is what upstream's `@_ and not defined $_[0]` tests as well)
function ExifTool:GetInfo(...)
    local saveOptions, saveMembers, savedMembers

    -- save necessary members to allow GetInfo to be called from within ExtractInfo
    if self.InExtract then
        saveMembers = { 'REQUESTED_TAGS', 'REQ_TAG_LOOKUP', 'IO_TAG_LIST' }
        savedMembers = {}
        for i, m in ipairs(saveMembers) do savedMembers[i] = self[m] end
    end
    if not (select('#', ...) > 0 and (...) == nil) then
        saveOptions = {}    -- save original options
        for k, v in pairs(self.OPTIONS) do saveOptions[k] = v end
        -- must set FILENAME so it isn't parsed from the arguments
        if self.FILENAME == nil then self.FILENAME = '' end
        self:ParseArguments(...)
    end

    -- get reference to list of tags for which we will return info
    local rtnTags, byValue, wildTags = self:SetFoundTags()

    -- build hash of tag information
    local info, ignored = {}, {}
    local conv = perlTruthy(self.OPTIONS.PrintConv) and 'PrintConv' or 'ValueConv'
    for _, tag in ipairs(rtnTags) do
        local val = self:GetValue(tag, conv)
        if val == nil then
            ignored[tag] = 1
        else
            info[tag] = val
        end
    end

    -- override specified tags with ValueConv value if necessary
    if #byValue > 0 then
        -- first determine the number of times each non-ValueConv value is used
        local nonVal = {}
        for _, tag in ipairs(rtnTags) do nonVal[tag] = (nonVal[tag] or 0) + 1 end
        for _, i in ipairs(byValue) do
            local tag = rtnTags[i + 1]
            nonVal[tag] = nonVal[tag] - 1
        end
        -- loop through ValueConv tags, updating tag keys and returned values
        for _, i in ipairs(byValue) do
            local tag = rtnTags[i + 1]
            local val = self:GetValue(tag, 'ValueConv')
            if val ~= nil then
                -- generate a new tag key like "Tag #" or "Tag #(1)"
                -- (through the facade: a Lua pattern has no alternation, and
                --  `( |$)` there would be the three literal characters " |$")
                local vtag = perl.subst(tag, '( |$)', ' #')
                if self.VALUE[vtag] == nil then
                    self.VALUE[vtag] = self.VALUE[tag]
                    tagCaseInsert(self.VALUE, vtag)
                    self.TAG_INFO[vtag] = self.TAG_INFO[tag]
                    self.TAG_EXTRA[vtag] = self.TAG_EXTRA[tag]
                    self.FILE_ORDER[vtag] = self.FILE_ORDER[tag]
                    -- remove existing PrintConv entry unless we are using it too
                    if not perlTruthy(nonVal[tag]) then info[tag] = nil end
                end
                rtnTags[i + 1] = vtag   -- store ValueConv value with new tag key
                info[vtag] = val        -- return ValueConv value
            end
        end
    end

    -- remove ignored tags from the list
    local reqTags = self.REQUESTED_TAGS or {}
    if next(ignored) then
        if #reqTags == 0 then
            local goodTags = {}
            for _, tag in ipairs(rtnTags) do
                if not ignored[tag] then goodTags[#goodTags + 1] = tag end
            end
            rtnTags = goodTags
            self.FOUND_TAGS = goodTags
        elseif #wildTags > 0 then
            -- only remove tags specified by wildcard
            local goodTags = {}
            local i = 0
            for _, tag in ipairs(rtnTags) do
                if #wildTags > 0 and i == wildTags[1] then
                    perl.shift(wildTags)
                    if not ignored[tag] then goodTags[#goodTags + 1] = tag end
                else
                    goodTags[#goodTags + 1] = tag
                end
                i = i + 1
            end
            rtnTags = goodTags
            self.FOUND_TAGS = goodTags
        end
    end

    -- return sorted tag list if provided with a list reference
    if self.IO_TAG_LIST then
        -- use file order by default if no tags specified
        -- (no such thing as 'Input' order in this case)
        local sort = self.OPTIONS.Sort
        if not (#reqTags > 0 or (perlTruthy(sort) and sort ~= 'Input')) then sort = 'File' end
        -- return tags in specified sort order
        -- (upstream assigns to the caller's array; a Lua table is filled in place)
        local ioTagList = self.IO_TAG_LIST
        local sorted = self:GetTagList(rtnTags, sort, self.OPTIONS.Sort2)
        for k = #ioTagList, 1, -1 do ioTagList[k] = nil end
        for k, tag in ipairs(sorted) do ioTagList[k] = tag end
    end

    -- restore original options and member variables
    if saveOptions then self.OPTIONS = saveOptions end
    if saveMembers then
        for i, m in ipairs(saveMembers) do self[m] = savedMembers[i] end
    end

    return info
end
function ExifTool:GetTagList(info, sort, sort2)

    local foundTags
    local ref = perl.ref(info)
    if ref == 'HASH' then
        local tags = perl.keys(info)
        foundTags = tags
    elseif ref == 'ARRAY' then
        foundTags = info
    end
    local fileOrder = self.FILE_ORDER

    if foundTags then
        -- make sure a FILE_ORDER entry exists for all tags
        -- (note: already generated bogus entries for FOUND_TAGS case below)
        for _, tag in ipairs(foundTags) do  -- (local $_: tag)
            if fileOrder[tag] ~= nil then goto next end
            fileOrder[tag] = 999
            ::next::
        end
    else
        if perlTruthy(info) and not perlTruthy(sort) then sort = info end
        foundTags = self.FOUND_TAGS or self:SetFoundTags()
        if not foundTags then return nil end
    end
    if not perlTruthy(sort) then sort = self.OPTIONS.Sort end

    -- return original list if no sort order specified
    if not (perlTruthy(sort) and sort ~= 'Input') then return table.move(foundTags, 1, #foundTags, 1, { }) end

    local isGroup, family = perl.isMatch(sort, [[^Group(\d*(:\d+)*)]])
    if sort == 'Tag' or sort == 'Alpha' then
        return perl.sort(foundTags)
    elseif isGroup then
        if not perlTruthy(family) then family = 0 end
        -- want to maintain a basic file order with the groups
        -- ordered in the way they appear in the file
        local groupCount, groupOrder = { }, { }
        local numGroups = 0
        for _, tag in ipairs(byFileOrder(foundTags, fileOrder)) do
            local group = self:GetGroup(tag, family)
            local num = groupCount[group]
            if not perlTruthy(num) then numGroups = numGroups + 1 num = numGroups groupCount[group] = num end
            groupOrder[tag] = num
        end
        if not perlTruthy(sort2) then sort2 = self.OPTIONS.Sort2 end
        if perlTruthy(sort2) then
            if sort2 == 'Tag' or sort2 == 'Alpha' then
                return perl.sort(foundTags, function(a, b)
                    local c = groupOrder[a] - groupOrder[b]
                    if c ~= 0 then return c end
                    return perl.cmp(a, b)
                end)
            elseif sort2 == 'Descr' then
                local desc = self:GetDescriptions(foundTags)
                return perl.sort(foundTags, function(a, b)
                    local c = groupOrder[a] - groupOrder[b]
                    if c ~= 0 then return c end
                    return perl.cmp(desc[a], desc[b])
                end)
            end
        end
        return byFileOrder(foundTags, fileOrder, groupOrder)
    elseif sort == 'Descr' then
        local desc = self:GetDescriptions(foundTags)
        return perl.sort(foundTags, function(a, b)
            local c = perl.cmp(desc[a], desc[b])
            if c ~= 0 then return c end
            return perl.cmp(a, b)
        end)
    else
        return byFileOrder(foundTags, fileOrder)
    end
end

--------------------------------------------------------------------------------
-- Get group name for specified tag
-- Inputs: 0) ExifTool object reference
--         1) tag key (or reference to tagInfo hash, not part of the public API)
--         2) [optional] group family (-1 to get extended group list, or multiple
--            families separated by colons to return multiple groups as a string)
-- Returns: Scalar context: group name (for family 0 if not otherwise specified)
--          List context: group name if family specified, otherwise list of
--          group names for each family.  Returns '' for undefined tag.
-- Notes: Multiple families may be specified with ':' in family argument (eg. '1:2')
-- (upstream GetGroup, ExifTool.pm:3810)
-- (port: the families GetGroup's fast path handles, number or string, with
--  the TAG_EXTRA key of each)
fastFamily = { [0] = 'G0', [1] = 'G1', [2] = 'G2', ['0'] = 'G0', ['1'] = 'G1', ['2'] = 'G2' }

--------------------------------------------------------------------------------
-- Get list of found tags in specified sort order
-- Inputs: 0) ExifTool object reference, 1) sort order ('File', 'Input', ...)
--         2) secondary sort order
-- Returns: List of tag keys in specified order
-- Notes: If not specified, sort order is taken from OPTIONS
function ExifTool:GetFoundTags(sort, sort2)
    local foundTags = self.FOUND_TAGS or self:SetFoundTags()
    if not foundTags then return nil end
    return self:GetTagList(foundTags, sort, sort2)
end

--------------------------------------------------------------------------------
-- Get list of requested tags
-- Inputs: 0) ExifTool object reference
-- Returns: List of requested tag keys
function ExifTool:GetRequestedTags()
    return self.REQUESTED_TAGS or {}
end

--------------------------------------------------------------------------------
-- Inputs: 0) ExifTool object reference
--         1) [optional] reference to info hash or tag list ref (default is found tags)
--         2) [optional] sort order ('File', 'Input', ...)
--         3) [optional] secondary sort order
-- Returns: List of tags in specified order
-- (port: the list is returned as a new table; an info hash -- a table
--  perl.ref calls HASH -- gives its keys in perl.keys order, where Perl's
--  hash order varies from run to run. A `<=>` of two numbers is their
--  difference, which perl.sort reads by its sign alone. The sorts by file
--  order, the frequent ones, are byFileOrder)
-- (port: `sort { $groupOrder{$a} <=> $groupOrder{$b} or $$fileOrder{$a} <=>
--  $$fileOrder{$b} } @$foundTags`, or by file order alone without
--  groupOrder: stable as Perl's mergesort -- a tie keeps the input order.
--  The tags are dealt out by order value, in input order, and the distinct
--  values are sorted as plain numbers; the group order, when given, is the
--  outer level of that.  Most order values belong to one tag: the first tag
--  of a value is kept as it is (first), only the further tags of a value
--  go into a list (more), created on the first tie)
local function byOrder(tags, order, missing, out)
    local first, more, orders, no = { }, nil, { }, 0
    for i = 1, #tags do
        local tag = tags[i]
        local o = order[tag] or missing
        if first[o] == nil then
            first[o] = tag
            no = no + 1
            orders[no] = o
        else
            more = more or { }
            local m = more[o]
            if m then m[#m + 1] = tag else more[o] = { tag } end
        end
    end
    tsort(orders)
    local n = #out
    for j = 1, no do
        local o = orders[j]
        n = n + 1
        out[n] = first[o]
        local m = more and more[o]
        if m then for k = 1, #m do n = n + 1 out[n] = m[k] end end
    end
    return out
end
function byFileOrder(foundTags, fileOrder, groupOrder)
    if not groupOrder then return byOrder(foundTags, fileOrder, 0, { }) end
    local groups, orders = { }, { }
    for _, tag in ipairs(foundTags) do
        local o = groupOrder[tag]
        local g = groups[o]
        if g then g[#g + 1] = tag else groups[o] = { tag } orders[#orders + 1] = o end
    end
    tsort(orders)
    local tags = { }
    for _, o in ipairs(orders) do byOrder(groups[o], fileOrder, 0, tags) end
    return tags
end

--------------------------------------------------------------------------------
-- Get tag value
-- Inputs: 0) ExifTool object reference
--         1) tag key or tag name with optional group names (case insensitive)
--            (or flattened tagInfo ref for getting field values, not part of public API)
--         2) [optional] Value type: PrintConv, ValueConv, Both, Raw, Bin or Rational, the
--            default is PrintConv or ValueConv, depending on the PrintConv option setting
--         3) raw field value (not part of public API)
-- Returns: Scalar context: tag value or undefined
--          List context: list of values or empty list
-- (port: Lua has no wantarray -- a true 4th argument asks for the list
--  context; @val/@prt/@raw of a Composite tag are val_a/prt/raw, and a
--  `next` of the conversion loop is `goto next`)
function ExifTool:GetValue(tag, type_, rawFieldValue, wantarray)
    local convTypes, tagInfo, valueConv, both, value = { }
    local rawValue = self.VALUE

    if type(tag) == 'table' then
        -- get the value of a structure field
        tagInfo = tag
        tag = tagInfo.Name
        value = rawFieldValue
        -- (note: type "Both" is not allowed for structure fields)
        if type_ ~= 'Raw' then
            convTypes[#convTypes + 1] = 'ValueConv'
            if type_ ~= 'ValueConv' then convTypes[#convTypes + 1] = 'PrintConv' end
        end
    else
        -- get specific tag key if tag has a group name
        -- (port: the plain find spares the regex call for a tag without a colon)
        local gp, tg
        if type(tag) == 'string' and tag:find(':', 1, true) then gp, tg = perl.matches(tag, [[^(.*):(.+)]]) end
        if gp then
            local i, key
            local keys_ = { }
            if rawValue[tg] == nil then
                local match = grepTagCase(rawValue, tg)
                if match then tg = match end
            end
            -- build list of tag keys in the order of priority (no index
            -- is top priority, otherwise higher index is higher priority)
            key, i = tg, self.DUPL_TAG[tg] or 0
            while true do
                if rawValue[key] ~= nil then keys_[#keys_ + 1] = key end
                if i <= 0 then break end
                key = tg .. ' (' .. i .. ')'
                i = i - 1
            end
            if #keys_ > 0 then
                -- (scalar context: the first match)
                key = self:GroupMatches(gp, keys_)
                if key then tag = key end
            end
        elseif type(tag) == 'string' and rawValue[tag] == nil and not tag:find(' ', 1, true) then
            -- fix case of tag name
            if rawValue[tag] == nil then
                -- (port: the first key in perl.keys order that equals the tag
                --  name but for case, as `last` stops upstream's loop there)
                local match = grepTagCase(rawValue, tag)
                if match then tag = match end
            end
        end
        -- figure out what conversions to do
        if --[[truthy]](type_ ~= nil and type_ ~= '' and type_ ~= '0') then
            if type_ == 'Rational' then return (self.TAG_EXTRA[tag] or { }).Rational end
            if type_ == 'Bin' then return (self.TAG_EXTRA[tag] or { }).BinVal end
        else
            type_ = perlTruthy(self.OPTIONS.PrintConv) and 'PrintConv' or 'ValueConv'
        end
        value = rawValue[tag]
        if value == nil then return end
        tagInfo = self.TAG_INFO[tag] or { }   -- (autovivified by the $$tagInfo{...} below)
        if tagInfo.Struct and type(value) == 'table' and perl.ref(value) ~= '' then
            -- must load XMPStruct.pl just in case (should already be loaded if
            -- a structure was extracted, but we could also arrive here if a simple
            -- list of values was stored incorrectly in a Struct tag)
            local XMP = require('lexiftool.XMP')    -- (its ConvertStruct loads XMPStruct.lua)
            -- convert strucure field values
            if type_ ~= 'Both' then
                -- (note: ConvertStruct handles the filtering and escaping too if necessary)
                return XMP.ConvertStruct(self, tagInfo, value, type_)
            end
            valueConv = XMP.ConvertStruct(self, tagInfo, value, 'ValueConv')
            value = XMP.ConvertStruct(self, tagInfo, value, 'PrintConv')
            -- (must not save these in $$self{BOTH} because the values may have been escaped)
            return valueConv, value
        end
        if type_ ~= 'Raw' then
            -- use values we calculated already if we stored them
            both = self.BOTH[tag]
            if both then
                if type_ == 'PrintConv' then
                    value = both[2]
                elseif type_ == 'ValueConv' then
                    value = both[1]
                    if value == nil then value = both[2] end
                else
                    valueConv, value = both[1], both[2]
                end
            else
                convTypes[#convTypes + 1] = 'ValueConv'
                if type_ ~= 'ValueConv' then convTypes[#convTypes + 1] = 'PrintConv' end
            end
        end
    end

    -- do the conversions
    local val_a, prt, raw
    for _, convType in ipairs(convTypes) do
        -- don't convert a scalar reference or structure
        -- (port: only a table can be a reference -- the type test spares the
        --  facade call for the usual string or number)
        if type(value) == 'table' and perl.ref(value) == 'SCALAR' and not perlTruthy(tagInfo.ConvertBinary) then break end
        local conv = tagInfo[convType]
        -- (port: an existing `PrintConv => undef` is false)
        if conv == nil or conv == false then
            if convType == 'ValueConv' then
                if not perlTruthy(tagInfo.Binary) then goto next end
                conv = '\\$val'  -- return scalar reference for binary values
            else
                -- use PRINT_CONV from tag table if PrintConv doesn't exist
                conv = tagInfo.Table and tagInfo.Table.PRINT_CONV
                if conv == nil then goto next end
                if tagInfo[convType] ~= nil then goto next end
            end
        end
        do
            -- save old ValueConv value if we want Both
            if type_ == 'Both' and convType == 'PrintConv' then valueConv = value end
            local i, val, vals, values, convList
            -- split into list if conversion is an array
            if isConvList(conv) then
                convList = conv
                conv = convList[1]
                local valList
                if type(value) == 'table' and perl.ref(value) == 'ARRAY' then
                    valList = { }
                    for n = 1, #value do valList[n] = value[n] end
                else
                    valList = perl.split(' ', value)
                end
                -- reorganize list if specified (Note: The writer currently doesn't
                -- relist values, so they may be grouped but the order must not change)
                local relist = tagInfo.Relist
                if relist then
                    local newList = { }
                    for _, oldIndex in ipairs(relist) do
                        local newVal
                        local join = { }
                        if type(oldIndex) == 'table' then
                            for _, n in ipairs(oldIndex) do
                                if valList[n + 1] ~= nil then join[#join + 1] = valList[n + 1] end
                            end
                            if #join > 0 then newVal = perl.join(' ', join) end
                        else
                            newVal = valList[oldIndex + 1]
                        end
                        if newVal ~= nil then newList[#newList + 1] = newVal end
                    end
                    value = newList
                else
                    value = valList
                end
                if #value == 0 then return end
            end
            -- initialize array so we can iterate over values in list
            if type(value) == 'table' and perl.ref(value) == 'ARRAY' then
                if tagInfo.RawJoin ~= nil then
                    val = perl.join(' ', value)
                else
                    i = 0
                    vals = value
                    val = vals[1]
                    values = { }
                end
            else
                val = value
            end
            -- loop through all values in list
            while true do
                if conv then
                    -- get values of required tags if this is a Composite tag
                    if perl.ref(val) == 'HASH' and not val_a and perlTruthy(tagInfo.IsComposite) then
                        -- disable escape of source values so we don't double escape them
                        local oldEscape = self.ESCAPE_PROC
                        self.ESCAPE_PROC = nil
                        -- temporarily delete filter so it isn't applied to the Require'd values
                        local oldFilter = self.OPTIONS.Filter
                        self.OPTIONS.Filter = nil
                        val_a, prt, raw = { }, { }, { }
                        -- (port: pairs, not perl.keys -- Perl's order of these keys
                        --  is random, and all it can decide is which Require'd
                        --  values were converted before a missing one returns)
                        for n in pairs(val) do
                            if val[n] ~= nil and not perlTruthy(perl.ref(val[n])) then
                                raw[n] = rawValue[val[n]]
                                val_a[n], prt[n] = self:GetValue(val[n], 'Both')
                                if val_a[n] == nil and tagInfo.Require and tagInfo.Require[n] then
                                    if oldFilter ~= nil then self.OPTIONS.Filter = oldFilter end
                                    self.ESCAPE_PROC = oldEscape
                                    return
                                end
                            end
                        end
                        if oldFilter ~= nil then self.OPTIONS.Filter = oldFilter end
                        self.ESCAPE_PROC = oldEscape
                        -- set $val to $val[0], or \@val for a CODE ref conversion
                        -- (port: a Composite ValueConv function takes \@val)
                        if convType == 'ValueConv' and type(conv) == 'function' then
                            val = val_a
                        else
                            val = val_a[0]
                        end
                    end
                    if type(conv) == 'table' then
                        -- look up converted value in hash
                        value = perl.hget(conv, val)
                        if value == nil then
                            if conv.BITMASK then
                                value = ExifTool.DecodeBits(val, conv.BITMASK, tagInfo.BitsPerWord)
                            else
                                 -- use alternate conversion routine if available
                                if conv.OTHER then
                                    local oldWarn = perl.SIG.__WARN__   -- (local $SIG{'__WARN__'})
                                    perl.SIG.__WARN__ = ExifTool.SetWarning
                                    ExifTool.evalWarning = nil
                                    value = conv.OTHER(val, nil, conv)
                                    if perlTruthy(ExifTool.evalWarning) then
                                        self:Warn(convType .. ' ' .. tag .. ': ' .. ExifTool.CleanWarning())
                                    end
                                    perl.SIG.__WARN__ = oldWarn
                                end
                                if value == nil then
                                    if perlTruthy(tagInfo.PrintHex) and val ~= nil and ExifTool.IsInt(val) and
                                        convType == 'PrintConv'
                                    then
                                        value = sprintf('Unknown (0x%x)', val)
                                    else
                                        value = 'Unknown (' .. perl.str(val) .. ')'
                                    end
                                end
                            end
                        end
                        -- override with our localized language PrintConv if available
                        local tmp
                        if self.CUR_LANG and convType == 'PrintConv' then
                            -- (no need to check for lang-alt tag names -- they won't have a PrintConv)
                            tmp = self.CUR_LANG[tagInfo.Name]
                            if type(tmp) == 'table' then tmp = tmp.PrintConv else tmp = nil end
                        end
                        if tmp then
                            if conv.BITMASK and perl.hget(conv, val) == nil then
                                local vals_ = perl.split(', ', value)
                                for n = 1, #vals_ do
                                    if tmp[vals_[n]] ~= nil then vals_[n] = tmp[vals_[n]] end
                                end
                                value = perl.join(', ', vals_)
                            else
                                tmp = perl.hget(tmp, value)
                                if tmp ~= nil then
                                    value = self:Decode(tmp, 'UTF8')
                                end
                            end
                        end
                    else
                        -- call subroutine or do eval to convert value
                        local oldWarn = perl.SIG.__WARN__   -- (local $SIG{'__WARN__'})
                        perl.SIG.__WARN__ = ExifTool.SetWarning
                        ExifTool.evalWarning = nil
                        -- (port: a conversion is a function either way, upstream's CODE
                        --  ref `&$conv($val, $self)` as well as its eval'd string, and
                        --  is called as conv(self, $val, ...) with what the string sees
                        --  besides: $tag, or for a Composite tag @prt and @raw after
                        --  \@val (ValueConv) or @val, @prt and @raw after $val
                        --  (PrintConv).  A die in it is perl.die, caught as upstream's
                        --  eval catches it; any other error is a port bug and
                        --  propagates with its traceback)
                        local ok = true
                        --### eval ValueConv/PrintConv ($val, $self, @val, @prt, @raw)
                        if conv == '\\$val' then
                            value = { ref = 'SCALAR', value = val }
                        elseif not val_a then
                            ok, value = perl.xpcall(conv, convErrorHandler, self, val, tag)
                        elseif convType == 'ValueConv' then
                            ok, value = perl.xpcall(conv, convErrorHandler, self, val, prt, raw)
                        else
                            ok, value = perl.xpcall(conv, convErrorHandler, self, val, val_a, prt, raw)
                        end
                        if not ok then
                            if not perl.isDie(value) then error(value, 0) end
                            ExifTool.evalWarning = value.msg    -- ($@ and $evalWarning = $@)
                            value = nil
                        end
                        if perlTruthy(ExifTool.evalWarning) then
                            self:Warn(convType .. ' ' .. tag .. ': ' .. ExifTool.CleanWarning())
                        end
                        perl.SIG.__WARN__ = oldWarn
                    end
                else
                    value = val
                end
                if not vals then break end
                -- must store a separate copy of each binary data value in the list
                if perl.ref(value) == 'SCALAR' then
                    local tval = value.value
                    value = { ref = 'SCALAR', value = tval }
                end
                -- save this converted value and step to next value in list
                if value ~= nil then values[#values + 1] = value end
                i = i + 1
                if i >= #vals then
                    if #values > 0 then value = values end
                    break
                end
                val = vals[i + 1]
                if convList then
                    local nextConv = convList[i + 1]
                    if nextConv and nextConv == 'REPEAT' then
                        convList = nil
                    else
                        conv = nextConv
                    end
                end
            end
            -- return undefined now if no value
            if value == nil then return end
            -- join back into single value if split for conversion list
            if convList and perl.ref(value) == 'ARRAY' then
                value = perl.join(convType == 'PrintConv' and '; ' or ' ', value)
            end
        end
        ::next::
    end
    if type_ == 'Both' then
        -- save both (unescaped) values because we often need them again
        -- (Composite tags need "Both" and often Require one tag for various Composite tags)
        if not both then self.BOTH[tag] = { valueConv, value } end
        -- escape values if necessary
        if self.ESCAPE_PROC then
            value = ExifTool.DoEscape(value, self.ESCAPE_PROC)
            if valueConv ~= nil then
                valueConv = ExifTool.DoEscape(valueConv, self.ESCAPE_PROC)
            else
                valueConv = value
            end
        elseif valueConv == nil then
            -- $valueConv is undefined if there was no print conversion done
            valueConv = value
        end
        local _
        _, value = self:Filter(self.OPTIONS.Filter, value)
        -- return Both values as a list (ValueConv, PrintConv)
        return valueConv, value
    end
    -- escape value if necessary
    if self.ESCAPE_PROC then value = ExifTool.DoEscape(value, self.ESCAPE_PROC) end

    -- filter if necessary
    if self.OPTIONS.Filter and type_ == 'PrintConv' then
        local _
        _, value = self:Filter(self.OPTIONS.Filter, value)
    end

    if perl.ref(value) == 'ARRAY' then
        if self.OPTIONS.ListItem ~= nil then
            value = perl.at(value, self.OPTIONS.ListItem)
        elseif wantarray then
            -- return array if requested
            return table.unpack(value)
        elseif type_ == 'PrintConv' and not perlTruthy(self.OPTIONS.List) then
            -- join PrintConv values in delimited string if List option not used
            -- and list contains simple scalars (otherwise return ARRAY ref)
            for _, v in ipairs(value) do if perl.ref(v) ~= '' then return value end end
            value = perl.join(self.OPTIONS.ListSep, value)
        end
    end
    return value
end

-- vendored Lang/*.pm translation tables, loaded lazily (mirrors Charset.LoadCharset);
-- all of `langs` except the default 'en' are ported, generated by
-- tools/gen_lang.pl
langCache = {}

function loadLang(name)
    if langCache[name] ~= nil then return langCache[name] end
    local ok, mod = pcall(require, 'lexiftool.Lang.' .. name)
    local tbl = (ok and mod) or false
    langCache[name] = tbl
    return tbl
end

--------------------------------------------------------------------------------
-- Get tag identification number
-- Inputs: 0) ExifTool object reference, 1) tag key
-- Returns: Scalar context: tag ID if available, otherwise ''
--          List context: 0) tag ID (or ''), 1) language code (or undef)
-- (Lua has no wantarray: the language code is always returned as the second
--  value, and a caller that wants only the ID simply ignores it)
function ExifTool:GetTagID(tag)
    local tagInfo = self.TAG_INFO[tag]
    if not (tagInfo and tagInfo.TagID ~= nil) then return '' end
    local id = tagInfo.KeysID or tagInfo.TagID
    return id, tagInfo.LangCode
end

--------------------------------------------------------------------------------
-- Get description for specified tag
-- Inputs: 0) ExifTool object reference, 1) tag key
-- Returns: Tag description
-- Notes: Will always return a defined value, even if description isn't available
function ExifTool:GetDescription(tag)
    local desc, name
    local tagInfo = self.TAG_INFO[tag]
    -- ($tagInfo won't be defined for missing tags extracted with -f)
    if tagInfo then
        -- use alternate language description if available
        -- (upstream `while ($$self{CUR_LANG})`: every path through the body
        --  ends in `last` or `return`, so it runs at most once -- ported as
        --  an `if`, with `found` false where upstream says `last`)
        if self.CUR_LANG then
            local found
            desc = self.CUR_LANG[tagInfo.Name]
            if perlTruthy(desc) then
                -- must look up Description if this tag also has a PrintConv
                if type(desc) == 'table' then desc = desc.Description end
                found = perlTruthy(desc)
            -- look up default language of lang-alt tag
            -- (ExifTool.pm:3777-3779: `($name = $$tagInfo{Name}) =~
            --  s/-$$tagInfo{LangCode}$//` -- a pattern built at runtime)
            elseif perlTruthy(tagInfo.LangCode) and
                perl.isMatchDyn(tagInfo.Name, '-' .. tagInfo.LangCode .. '$')
            then
                name = perl.substDyn(tagInfo.Name, '-' .. tagInfo.LangCode .. '$', '')
                desc = self.CUR_LANG[name]
                if type(desc) == 'table' then desc = desc.Description end
                if perlTruthy(desc) then
                    desc = desc .. ' (' .. tagInfo.LangCode .. ')'
                    found = true
                end
            end
            if found then
                -- escape description if necessary
                if self.ESCAPE_PROC then desc = ExifTool.DoEscape(desc, self.ESCAPE_PROC) end
                -- return description in proper Charset
                return self:Decode(desc, 'UTF8')
            end
        end
        desc = tagInfo.Description
    end
    -- just make the tag more readable if description doesn't exist
    if not perlTruthy(desc) then
        desc = ExifTool.MakeDescription(ExifTool.GetTagName(tag))
        -- save description in tag information
        if tagInfo then tagInfo.Description = desc end
    end
    return desc
end
function ExifTool:GetGroup(tag, family)
    local tagInfo, groups, families, simplify, byTagInfo, ex, noID
    local grp = {}  -- (upstream @groups, 0-based; $groups is the tagInfo hash)
    if type(tag) == 'table' then
        tagInfo = tag
        tag = tagInfo.Name
        -- set flag so we don't get extra information for an extracted tag
        byTagInfo = true
        ex = { }
    else
        tagInfo = self.TAG_INFO[tag] or { }
        ex = self.TAG_EXTRA[tag] or { }
    end
    groups = tagInfo.Groups
    -- fill in default groups unless already done
    -- (after this, Groups 0-2 in tagInfo are guaranteed to be defined)
    if not tagInfo.GotGroups then
        local tagTablePtr = tagInfo.Table or { GROUPS = { } }
        -- construct our group list
        if not groups then groups = { } tagInfo.Groups = groups end
        -- fill in default groups
        for i = 0, 2 do
            if not perlTruthy(groups[i]) then groups[i] = (tagTablePtr.GROUPS or {})[i] or '' end
        end
        -- set flag indicating group list was built
        tagInfo.GotGroups = 1
    end
    -- (port fast path for the bulk of all calls, one plain family 0, 1 or 2:
    --  the same results as the general code below -- for 0 and 2 its
    --  `return($$ex{"G$family"} || $$groups{$family}) if $family == 0 or
    --  $family == 2`, for 1 its `$groups[1] = $$ex{G1} =~ /^\+(.*)/ ? ...`
    --  plus `return $groups[$family] || '' if $family > 0` -- without the
    --  regex test of the family, the group list and the tag ID group)
    local exKey = fastFamily[family]
    if exKey then
        local g
        if exKey == 'G1' then
            g = groups[1]
            local g1 = ex.G1
            if --[[truthy]](g1 ~= nil and g1 ~= '' and g1 ~= '0') then
                -- (port prefilter: a match needs a
                --  leading '+', which few G1 values have)
                local g1s = perl.str(g1)
                local m = string.byte(g1s, 1) == 43 and perl.matches(g1s, [[^\+(.*)]]) or nil
                if m then g = g .. m else g = g1 end
            end
            if --[[truthy]](g ~= nil and g ~= '' and g ~= '0') then return g end
            return ''
        end
        g = ex[exKey]
        if perlTruthy(g) then return g end
        return groups[exKey == 'G0' and 0 or 2]
    end
    -- (Perl `$$ex{X} || $y`)
    local function exOr(k, y)
        if perlTruthy(ex[k]) then return ex[k] end
        return y
    end
    if family ~= nil and family ~= -1 and family ~= '-1' then  -- (Perl `$family ne '-1'`)
        if perl.matches(perl.str(family), [=[[^\d]]=]) then
            families = perl.findAll(perl.str(family), [[\d+]])
            for i = 1, #families do families[i] = tonumber(families[i]) end
            if #families == 0 then return exOr('G0', groups[0]) end
            if not perl.matches(perl.str(family), [[^:]]) then simplify = true end
            family = nil
            for i = 0, 2 do grp[i] = groups[i] end
            if #families == 1 and families[1] ~= 7 then noID = true end
        else
            family = tonumber(family)
            if family == 0 or family == 2 then return exOr('G' .. family, groups[family]) end
            grp[1] = groups[1]
        end
    else
        -- (Lua has no wantarray: upstream's scalar-context
        --  `return($$ex{G0} || $$groups{0}) unless wantarray` is GetGroup(tag, 0))
        for i = 0, 2 do grp[i] = groups[i] end
    end
    grp[3] = 'Main'
    -- (port prefilter: a match needs a trailing ')', which few tag keys have)
    local tagStr = perl.str(tag)
    local copyNum = string.byte(tagStr, -1) == 41 and perl.matches(tagStr, [[\((\d+)\)$]]) or nil
    grp[4] = (copyNum and copyNum ~= '0') and ('Copy' .. copyNum) or ''
    -- handle dynamic group names if necessary
    if not byTagInfo then
        if perlTruthy(ex.G0) then grp[0] = ex.G0 end
        if perlTruthy(ex.G1) then
            -- (port prefilter: a leading '+' is needed)
            local g1s = perl.str(ex.G1)
            local m = string.byte(g1s, 1) == 43 and perl.matches(g1s, [[^\+(.*)]]) or nil
            if m then grp[1] = grp[1] .. m else grp[1] = ex.G1 end
        end
        if perlTruthy(ex.G3) then grp[3] = 'Doc' .. ex.G3 end
        if ex.G5 ~= nil then grp[5] = exOr('G5', grp[1]) end
        if ex.G6 ~= nil then
            if grp[5] == nil then grp[5] = '' end  -- (can't leave a hole in the array)
            grp[6] = ex.G6
        end
        if perlTruthy(ex.G8) then
            grp[7] = ''
            grp[8] = ex.G8
        end
        -- generate tag ID group names unless obviously not needed
        if not noID then
            local id = tagInfo.KeysID or tagInfo.TagID
            if id == nil then
                id = ''   -- (just to be safe)
            elseif (math.type(id) == 'integer' and id >= 0) or perl.matches(perl.str(id), [[^\d+$]]) then
                -- (a non-negative integer ID always matches; the regex is for strings)
                if perlTruthy(self.OPTIONS.HexTagIDs) then id = sprintf('0x%x', id) end
            -- (port prefilter: the substitution changes only an ID with a byte
            --  outside [-_A-Za-z0-9]; the ID group below is the same string)
            elseif perl.str(id):find('[^%-_A-Za-z0-9]') then
                id = perl.subst(perl.str(id), [[([^-_A-Za-z0-9])]],
                    function(c) return sprintf('%.2x', c:byte()) end, 'g')
            end
            grp[7] = 'ID-' .. perl.str(id)
            for f = 5, 6 do
                if grp[f] == nil then grp[f] = '' end
            end
        end
    end
    if family ~= nil and family ~= 0 then  -- (Perl `if ($family)`; -1 is true)
        if family > 0 then
            if perlTruthy(grp[family]) then return grp[family] end
            return ''
        end
        -- add additional matching group names to list
        -- eg) for MIE-Doc, also add MIE1, MIE1-Doc, MIE-Doc1 and MIE1-Doc1
        -- and for MIE2-Doc3, also add MIE2, MIE-Doc3, MIE2-Doc and MIE-Doc
        local m1, m2, m3 = perl.matches(grp[1], [[^MIE(\d*)-(.+?)(\d*)$]])
        if m1 then
            grp[#grp + 1] = 'MIE' .. (m1 ~= '' and m1 or '1')
            grp[#grp + 1] = 'MIE' .. (m1 ~= '' and '' or '1') .. '-' .. m2 .. m3
            grp[#grp + 1] = 'MIE' .. m1 .. '-' .. m2 .. (m3 ~= '' and '' or '1')
            grp[#grp + 1] = 'MIE' .. (m1 ~= '' and '' or '1') .. '-' .. m2 .. (m3 ~= '' and '' or '1')
        end
    end
    if families then
        local grps = {}
        -- create list of group names (without identical adjacent groups if simplifying)
        for _, f in ipairs(families) do
            local g = grp[f]
            local skip = false
            if not perlTruthy(g) then
                if simplify then skip = true else g = '' end
            end
            if not skip and not (simplify and #grps > 0 and g == grps[#grps]) then
                grps[#grps + 1] = g
            end
        end
        -- remove leading "Main:" if simplifying
        if simplify and #grps > 1 and grps[1] == 'Main' then table.remove(grps, 1) end
        -- return colon-separated string of group names
        return table.concat(grps, ':')
    end
    return grp
end

--------------------------------------------------------------------------------
-- Get group names for specified tags
-- Inputs: 0) ExifTool object reference
--         1) [optional] information hash reference (default all extracted info)
--         2) [optional] group family (default 0)
-- Returns: List of group names in alphabetical order
function ExifTool:GetGroups(info, family)

    -- figure out our arguments
    if type(info) ~= 'table' then   -- (ref $info ne 'HASH')
        family = info
        info = self.VALUE
    end
    if family == nil then family = 0 end

    -- get a list of all groups in specified information
    local groups = { }
    for _, tag in ipairs(perl.keys(info)) do
        groups[self:GetGroup(tag, family)] = 1
    end
    return perl.sort(perl.keys(groups))
end

--------------------------------------------------------------------------------
-- Set priority for group where new values are written
-- Inputs: 0) ExifTool object reference,
--         1-N) group names (reset to default if no groups specified)
-- - used when new tag values are set (ie. before files are written)
function ExifTool:SetNewGroups(...)
    local groups = { ... }
    if #groups == 0 then groups = { table.unpack(defaultWriteGroups) } end
    local count = #groups * 10
    local priority = { }
    for _, group in ipairs(groups) do  -- (local $_: group)
        priority[lc(group)] = count
        count = count - 10
    end
    priority.file = 500      -- 'File' group is always written (Comment)
    priority.composite = 500 -- 'Composite' group is always written
    -- set write priority (higher # is higher priority)
    self.WRITE_PRIORITY = priority
    self.WRITE_GROUPS = groups
end
--------------------------------------------------------------------------------
-- Build Composite tags from Require'd/Desire'd tags
-- Inputs: 0) ExifTool object reference, 1) flag to build only tags that require
--         tags from alternate files (without this, these tags are ignored)
-- Note: Tag values are calculated in alphabetical order unless a tag Require's
--       or Desire's another Composite tag, in which case the calculation is
--       deferred until after the other tag is calculated.
-- (port: a Lua `goto nextTag` is upstream's `next COMPOSITE_TAG`; the value
--  stored for a Composite tag is %tagKey with the CompositeKeys metatable, and
--  FoundTag evaluates a Composite RawConv on it as upstream's does)
-- (port helper: the split of a Require/Desire/Inhibit string by the two
--  matches of the loop below, remembered per string.  The strings are the
--  constants of the Composite tables, yet upstream matches them again for
--  every tag, file and pass; through the facade (PCRE2) that was ~20 ms of
--  the 185 test images.  Returns the match flag, $1 and $2 of /^(.*):(.+)/
--  and, for a match, $1 of /\b(File\d+):/i)
local reqTagSplit = { }
local function splitReqTag(reqTag)
    local sp = reqTagSplit[reqTag]
    if sp == nil then
        local m, reqGroup, name = perl.isMatch(reqTag, [[^(.*):(.+)]])
        local fileGroup = m and perl.matches(reqTag, [[(?i)\b(File\d+):]]) or nil
        sp = { m, reqGroup, name, fileGroup }
        reqTagSplit[reqTag] = sp
    end
    return sp[1], sp[2], sp[3], sp[4]
end
-- (port helper: `sort keys %$compTable` without the special keys -- the
--  TagTableKeys + tsort of BuildCompositeTags -- kept from the last call.
--  The kept list is used only while the table has exactly its keys: as many
--  keys that are not special tags, and each of the list's keys present
--  (values do not count, the loop reads them afresh), so a change by
--  AddCompositeTags, a config file or any other code needs no report.  The
--  order of a key set is fixed (bytewise, see perl.keys).  Sorting the ~100
--  keys for every file was ~3 ms of the test images.
--  The list is read only: BuildCompositeTags replaces it, never changes it.)
local compTagList = { }     -- { table, sorted key list }
local function compositeTagList(compTable)
    local list = compTagList[1] == compTable and compTagList[2]
    if list then
        local n, m = 0, #list
        for k in next, compTable do
            if not specialTags[k] then
                n = n + 1
                if n > m then break end
            end
        end
        if n == m then
            for i = 1, m do
                if rawget(compTable, list[i]) == nil then n = -1; break end
            end
            if n == m then return list end
        end
    end
    -- my @tagList = sort keys %$compTable;
    list = ExifTool.TagTableKeys(compTable)
    tsort(list)
    compTagList[1], compTagList[2] = compTable, list
    return list
end
ExifTool._compositeTagList = compositeTagList   -- (test hook)

function ExifTool:BuildCompositeTags(altOnly)
    self.BuildingComposite = 1

    -- (port: upstream always has Exif.pm and its Composite tags loaded; this
    --  port loads Exif.lua only when a file needs it, so it is made sure of
    --  here -- loading it adds its Composite tags, see AddCompositeTags)
    require('lexiftool.Exif')
    local compTable = ExifTool.GetTagTable('lexiftool.ExifTool.Composite')
    -- (port: TagTableKeys + tsort, kept per key set, see compositeTagList)
    local tagList = compositeTagList(compTable)
    local rawValue = self.VALUE
    local compKeys = self.COMP_KEYS
    local cache, allBuilt = { }, nil

    while true do
        local notBuilt, deferredTags = { }, { }
        for _, t in ipairs(tagList) do
            if not ExifTool.specialTags[t] then notBuilt[compTable[t].Name] = 1 end
        end
        for _, tag in ipairs(tagList) do
            if ExifTool.specialTags[tag] then goto nextTag end
            local tagInfo = self:GetTagInfo(compTable, tag)
            if not tagInfo then goto nextTag end
            local tagName = compTable[tag].Name
            -- put required tags into array and make sure they all exist
            local subDoc = (--[[truthy]](tagInfo.SubDoc ~= nil and tagInfo.SubDoc ~= 0) and perlTruthy(self.DOC_COUNT))
            local require = tagInfo.Require or { }
            local desire  = tagInfo.Desire  or { }
            local inhibit = tagInfo.Inhibit or { }
            -- loop through sub-documents if necessary
            local docNum = 0
            while true do
                local tagKey, found, requireAlt = setmetatable({ }, CompositeKeys), nil, nil
                -- save Require'd and Desire'd tag values in list
                local index = 0
                while true do
                    local reqTag = require[index] or desire[index] or inhibit[index]
                    if not reqTag then
                        -- allow Composite with no Require'd or Desire'd tags
                        if index == 0 then found = 1 end
                        break
                    end
                    if subDoc then
                        -- handle SubDoc tags specially to cache tag keys for faster
                        -- processing when there are a large number of sub-documents
                        -- - get document number from the tag groups if specified,
                        --   otherwise we are looping through all documents for this tag
                        local doc
                        local docMatch, _, docN = perl.isMatch(reqTag, [[\b(Main|Doc(\d+)):]])
                        if docMatch then
                            reqTag = perl.subst(reqTag, [[\b(Main|Doc(\d+)):]], '')
                            doc = perlTruthy(docN) and perl.num(docN) or 0
                        else
                            doc = docNum
                        end
                        -- make fast lookup for keys of this tag with specified groups other than doc group
                        -- (similar to code in InsertTagValues(), but this is case-sensitive)
                        local cacheTag = cache[reqTag]
                        if not cacheTag then
                            cacheTag = { }
                            cache[reqTag] = cacheTag
                            local reqGroup = perl.matches(reqTag, [[^(.*):]])
                            if reqGroup then reqTag = perl.subst(reqTag, [[^(.*):]], '') end
                            local i, key
                            local keys = { }
                            -- build list of tag keys in order of precedence
                            key, i = reqTag, self.DUPL_TAG[reqTag] or 0
                            while true do
                                if rawValue[key] ~= nil then keys[#keys + 1] = key end
                                if i <= 0 then break end
                                key = reqTag .. ' (' .. i .. ')'
                                i = i - 1
                            end
                            if reqGroup ~= nil then keys = self:GroupMatches(reqGroup, keys, true) end
                            -- loop through tags in reverse order of precedence so the higher
                            -- priority tag will win in the case of duplicates within a doc
                            for j = #keys, 1, -1 do
                                local k = keys[j]
                                local g3 = self.TAG_EXTRA[k] and self.TAG_EXTRA[k].G3
                                cacheTag[perlTruthy(g3) and perl.num(g3) or 0] = k
                            end
                        end
                        -- (set $reqTag to a bogus key if not found)
                        reqTag = cacheTag[doc] or (reqTag .. ' (0)')
                    else
                        -- (port: } elsif ($reqTag =~ /^(.*):(.+)/) { -- remembered
                        --  per string with the File match below, see splitReqTag)
                        local m, reqGroup, name, fileGroup = splitReqTag(reqTag)
                        if m then
                            if reqGroup == 'Composite' and notBuilt[name] then
                                -- defer only until all other tags are built if
                                -- we are inhibiting based on another Composite tag
                                if not (inhibit[index] and allBuilt) then
                                    deferredTags[#deferredTags + 1] = tag
                                    goto nextTag
                                end
                            end
                            local i, key, altFile
                            local keys = { }
                            local et = self
                            -- get tags from alternate file if a family 8 group was specified
                            -- (fileGroup: $1 of $reqTag =~ /\b(File\d+):/i, from splitReqTag)
                            if fileGroup and self.ALT_EXIFTOOL[fileGroup] then
                                et = self.ALT_EXIFTOOL[fileGroup]
                                altFile = fileGroup
                                -- set flags indicating we require tags from alternate files
                                self.DoAltComposite = 1
                                requireAlt = 1
                            end
                            -- (CAREFUL! keys may not be sequential if one was deleted)
                            key, i = name, et.DUPL_TAG[name] or 0
                            while true do
                                if et.VALUE[key] ~= nil then keys[#keys + 1] = key end
                                if i <= 0 then break end
                                key = name .. ' (' .. i .. ')'
                                i = i - 1
                            end
                            -- make sure the necessary information is available from the alternate file
                            if altFile then self:CopyAltInfo(altFile, keys) end
                            -- find first matching tag
                            key = self:GroupMatches(reqGroup, keys)
                            reqTag = key or (name .. ' (0)')
                        elseif notBuilt[reqTag] and not inhibit[index] then
                            -- calculate this tag later if it relies on another
                            -- Composite tag which hasn't been calculated yet
                            deferredTags[#deferredTags + 1] = tag
                            goto nextTag
                        end
                    end
                    if rawValue[reqTag] ~= nil then
                        if inhibit[index] then
                            found = 0
                            break
                        else
                            found = 1
                        end
                    elseif require[index] then
                        found = 0
                        break   -- don't continue since we require this tag
                    end
                    tagKey[index] = reqTag
                    index = index + 1
                end
                -- stop now if this requires alternate tags and we aren't building them
                if --[[truthy]](requireAlt ~= nil) ~= --[[truthy]](altOnly ~= nil) then break end
                if docNum ~= 0 then
                    if found == 1 then
                        self.DOC_NUM = docNum
                        -- save pointers to all used tag keys
                        for k, key in pairs(tagKey) do
                            if not compKeys[key] then compKeys[key] = { } end
                            compKeys[key][#compKeys[key] + 1] = { tagKey, k }
                        end
                        self:FoundTag(tagInfo, tagKey)
                        self.DOC_NUM = nil
                    end
                    docNum = docNum + 1
                    if docNum > perl.num(self.DOC_COUNT) then break end
                    goto nextDoc
                elseif found == 1 then
                    notBuilt[tagName] = nil -- this tag is OK to build now
                    -- keep track of all Require'd tag keys
                    for _, key in pairs(tagKey) do -- luacheck: ignore 512
                        -- only tag keys with same name as a Composite tag
                        -- can be replaced (also eliminates keys with
                        -- instance numbers which can't be replaced either)
                        if not compositeID[key] then goto nextKey end
                        ::nextKey::
                    end
                    -- save pointers to all used tag keys
                    for k, key in pairs(tagKey) do
                        if not compKeys[key] then compKeys[key] = { } end
                        compKeys[key][#compKeys[key] + 1] = { tagKey, k }
                    end
                    -- save reference to tag key lookup as value for Composite tag
                    self:FoundTag(tagInfo, tagKey)
                elseif found == nil then
                    notBuilt[tagName] = nil -- tag can't be built anyway
                end
                if not subDoc then break end
                -- don't process sub-documents if there is no chance to build this tag
                -- (can be very time-consuming if there are many docs)
                if next(require) ~= nil then
                    for _, r in pairs(require) do
                        local reqTag = perl.subst(r, [[.*:]], '')
                        if rawValue[reqTag] == nil then goto nextTag end
                    end
                    docNum = 1   -- go ahead and process the 1st sub-document
                else
                    local try = type(tagInfo.SubDoc) == 'table' and tagInfo.SubDoc or ExifTool.TagTableKeys(desire)
                    -- at least one of the specified desire tags must exist
                    for _, t in ipairs(try) do
                        local desTag = desire[t]
                        if desTag then
                            desTag = perl.subst(desTag, [[.*:]], '')
                            if rawValue[desTag] ~= nil then docNum = 1 break end
                        end
                    end
                    if docNum == 0 then break end
                end
                ::nextDoc::
            end
            ::nextTag::
        end
        if #deferredTags == 0 then break end
        if #deferredTags == #tagList then
            if allBuilt then
                -- everything was deferred in the last pass,
                -- must be a circular dependency
                perl.warn("Circular dependency in Composite tags\n")
                break
            end
            allBuilt = 1  -- try once more, ignoring Composite Inhibit tags
        end
        tagList = deferredTags -- calculate deferred tags now
    end
    self.BuildingComposite = nil
end

--------------------------------------------------------------------------------
-- Get reference to Composite tag info hash
-- Inputs: 0) case-sensitive Composite tag name
-- Returns: tagInfo hash or undef
function ExifTool.GetCompositeTagInfo(tag)
    if not compositeID[tag] then return nil end
    return ExifTool.Composite[compositeID[tag][1]]
end

--------------------------------------------------------------------------------
-- Return List ExifTool API options
-- Returns: 0) reference to list of available options -- each entry is a list
--            [0=option name, 1=default value, 2=description]
function ExifTool.AvailableOptions()
    return availableOptions
end

--------------------------------------------------------------------------------
-- Get tag name (removes copy index)
-- Inputs: 0) Tag key
-- Returns: Tag name
function ExifTool.GetTagName(tag)
    return perl.str(tag or ''):match('^([^ \t\n\r\f\v]+)')
end

--------------------------------------------------------------------------------
-- Get list of shortcuts
-- Returns: Shortcut list (sorted alphabetically)
function ExifTool.GetShortcuts()
    local Shortcuts = require('lexiftool.Shortcuts')
    local list = {}
    for k in pairs(Shortcuts.Main) do list[#list + 1] = k end
    tsort(list)
    return list
end

--------------------------------------------------------------------------------
-- Get file type for specified extension
-- Inputs: 0) file name or extension (case is not significant),
--            or FileType value if a description is requested
--         1) flag to return long description instead of type ('0' to return any recognized type)
-- Returns: File type (or desc) or undef if extension not supported or if
--          description is the same as the input FileType.  In list context,
--          may return more than one file type if the file may be different formats.
--          Returns list of all supported extensions if no file specified
-- (Lua: Perl's calling context is the third argument -- true for list
--  context, where the types come back as multiple return values;
--  GetFileTypeList below collects them into a table.  Without a file, the
--  list of extensions is returned as a table.)
function ExifTool.GetFileType(file, desc, wantarray)
    if file == nil then
        local types = { }
        if desc ~= nil and perl.str(desc) == '0' then
            -- return all recognized types
            types = perl.sort(perl.keys(fileTypeLookup))
        else
            -- return all supported types
            for _, k in ipairs(perl.sort(perl.keys(fileTypeLookup))) do
                local module = moduleName[k]
                if module == nil then module = moduleName[fileTypeLookup[k]] end
                if not (module ~= nil and perl.str(module) == '0') then perl.push(types, k) end
            end
        end
        return types
    end
    local fileType, subType
    local fileExt = ExifTool.GetFileExtension(file)
    if not perlTruthy(fileExt) then
        local m1 = perl.matches(file, [[ \((.*)\)$]])
        if m1 ~= nil then
            file = perl.subst(file, [[ \((.*)\)$]], '')
            subType = m1
            fileExt = ExifTool.GetFileExtension(file)
        end
        if not perlTruthy(fileExt) then fileExt = uc(file) end
    end
    if perlTruthy(fileExt) then fileType = fileTypeLookup[fileExt] end -- look up the file type
    while perlTruthy(fileType) and type(fileType) ~= 'table' do fileType = fileTypeLookup[fileType] end
    -- return description if specified
    -- (allow input $file to be a FileType for this purpose)
    if perlTruthy(desc) then
        if fileType then
            if ExifTool.static_vars.OverrideFileDescription and ExifTool.static_vars.OverrideFileDescription[fileExt] then
                desc = ExifTool.static_vars.OverrideFileDescription[fileExt]
            else
                desc = fileType[2]
            end
        else
            desc = perlTruthy(fileDescription[file]) and fileDescription[file] or file
        end
        if perlTruthy(subType) then desc = desc .. ', ' .. subType end
        return desc
    elseif fileType and (desc == nil or perl.str(desc) ~= '0') then
        -- return only supported file types
        local mod = moduleName[fileType[1]]
        if mod ~= nil and perl.str(mod) == '0' then fileType = nil end
    end
    if not fileType then return end
    fileType = fileType[1]      -- get file type (or list of types)
    if wantarray then
        if type(fileType) == 'table' then return table.unpack(fileType) end
    elseif perlTruthy(fileType) then
        if type(fileType) == 'table' then fileType = fileExt end
    end
    return fileType
end

--------------------------------------------------------------------------------
-- GetFileType in list context (`@fileTypeList = GetFileType($infile)`): an
-- extension that may be more than one type (PFM is a Font or a Portable
-- FloatMap) yields them all, in order.
--------------------------------------------------------------------------------
function ExifTool.GetFileTypeList(file, desc)
    return { ExifTool.GetFileType(file, desc, true) }
end

--------------------------------------------------------------------------------
-- Return true if we can write the specified file type
-- Inputs: 0) file name or ext
-- Returns: true if writable, 0 if not writable, '' if not writable due to extension,
--          undef if unrecognized
function ExifTool.CanWrite(file)
    if not perlTruthy(file) then return nil end
    local type_ = ExifTool.GetFileTypeList(file)[1]
    if not type_ then return nil end
    if noWriteFile[type_] then
        -- can't write TIFF files with certain extensions (various RAW formats)
        local ext = ExifTool.GetFileExtension(file) or perl.uc(file)
        if perlTruthy(ext) then
            for _, e in ipairs(noWriteFile[type_]) do
                if e == ext then return '' end
            end
            return 1
        end
    end
    if onlyWriteFile[type_] then
        local ext = ExifTool.GetFileExtension(file) or perl.uc(file)
        if perlTruthy(ext) then
            for _, e in ipairs(onlyWriteFile[type_]) do
                if e == ext then return 1 end
            end
            return 0
        end
    end
    for _, t in ipairs(writeTypes) do
        if t == type_ then return 1 end
    end
    return nil
end

--------------------------------------------------------------------------------
-- Return true if we can create the specified file type
-- Inputs: 0) file name or ext
-- Returns: true if creatable, 0 if not writable, undef if unrecognized
function ExifTool.CanCreate(file)
    if not perlTruthy(file) then return nil end
    local ext = ExifTool.GetFileExtension(file) or perl.uc(file)
    local type_ = ExifTool.GetFileType(file)
    if not type_ then return nil end
    if createTypes[ext] or createTypes[type_] then return 1 end
    return 0
end

--------------------------------------------------------------------------------
-- Return list of ordered keys if available, otherwise just sort alphabetically
-- Inputs: 0) hash ref
-- Returns: List of ordered/sorted keys
function ExifTool.OrderedKeys(h)
    local ordered = h._ordered_keys_
    if ordered then
        local list = {}
        for i = 1, #ordered do list[i] = ordered[i] end
        return list
    end
    local keys = {}
    for k in pairs(h) do keys[#keys + 1] = k end
    tsort(keys)
    return keys
end

-- Initialize member variables before reading or writing a new file
-- Inputs: 0) ExifTool object reference
function ExifTool:Init()
    -- delete all DataMember variables (lower-case names)
    for _, k in ipairs(perl.grep('[a-z]', perl.keys(self))) do self[k] = nil end
    -- reset static variables
    ExifTool.static_vars = {
        KeepUTCTime = self.OPTIONS.KeepUTCTime,
        SystemTimeRes = self.OPTIONS.SystemTimeRes,
    }
    self.FOUND_TAGS = nil       -- list of found tags
    self.EXIF_DATA = nil        -- the EXIF data block
    self.EXIF_POS = nil         -- EXIF position in file
    self.FIRST_EXIF_POS = nil   -- position of first EXIF in file
    self.HTML_DUMP = nil        -- html dump information
    self.SET_GROUP0 = nil       -- group0 name override
    self.SET_GROUP1 = nil       -- group1 name override
    self.DOC_NUM = nil          -- current embedded document number
    self.DOC_COUNT  = 0         -- count of embedded documents processed
    self.BASE       = 0         -- base for offsets from start of file
    self.FILE_ORDER = { }       -- * hash of tag order in file ('*' = based on tag key)
    self.VALUE      = { }       -- * hash of raw tag values
    self.BOTH       = { }       -- * hash for Value/PrintConv values of Require'd tags
    self.TAG_INFO   = { }       -- * hash of tag information
    self.TAG_EXTRA  = { }       -- * hash of extra tag information (dynamic group names)
    self.PRIORITY   = { }       -- * priority of current tags
    self.LIST_TAGS  = { }       -- hash of tagInfo refs for active List-type tags
    self.PROCESSED  = { }       -- hash of processed directory start positions
    self.DIR_COUNT  = { }       -- count various types of directories
    self.DUPL_TAG   = { }       -- last-used index for duplicate-tag keys
    self.WAS_WARNED = { }       -- number of times each warning was issued
    self.WRITTEN    = { }       -- list of tags written (selected tags only)
    self.FORCE_WRITE= { }       -- ForceWrite lookup (set from ForceWrite tag)
    self.FOUND_DIR  = { }       -- hash of directory names found in file
    self.COMP_KEYS  = { }       -- lookup for tag keys used in Composite tags
    self.PATH       = { }       -- current subdirectory path in file when reading
    self.NUM_FOUND  = 0         -- total number of tags found (incl. duplicates)
    self.CHANGED    = 0         -- number of tags changed (writer only)
    self.INDENT     = '  '      -- initial indent for verbose messages
    self.PRIORITY_DIR = ''      -- the priority directory name
    self.LOW_PRIORITY_DIR = { PreviewIFD = 1 } -- names of priority 0 directories
    self.TIFF_TYPE  = ''        -- type of TIFF data (APP1, TIFF, NEF, etc...)
    self.FMT_EXPR   = nil       -- current advanced formatting expression
    self.HAS_DOC    = { }       -- lookup for all document numbers in this file
    self.Make       = ''        -- camera make
    self.Model      = ''        -- camera model
    self.CameraType = ''        -- Olympus camera type
    self.FileType   = ''        -- identified file type
    if perlTruthy(self:Options('HtmlDump')) then
        self.HTML_DUMP = require('lexiftool.HtmlDump'):new()
    end
    -- make sure our TextOut is a file reference
    if perl.ref(self.OPTIONS.TextOut) == '' then self.OPTIONS.TextOut = io.stdout end
end

-- (names of all available options, standing in for Perl's `exists` test
--  on the OPTIONS hash below)
optionExists = { }
for _, o in ipairs(availableOptions) do optionExists[o[1]] = true end
-- (and the same names by their lower-case form: for a plain name the grep
--  /^$param$/i below is a case-insensitive comparison, so it is a lookup
--  here instead of one dynamic regex per option -- a name that is no option,
--  e.g. XMP's Options('BlockExtract'), would otherwise run ~100 regexes on
--  every call; the option names are distinct in lower case; built on the
--  first such call, not at load time, where it would cost every start)

--------------------------------------------------------------------------------
-- Purge temporary tags from memory and set purge flag for next time
-- Inputs: 0) false=disable purging, true=enable purging, and
--            purge now if number of digits in tags to purge >= flag
function ExifTool.Purge(flag)
    purgeFlag = perlTruthy(flag) and flag or 0
    if #purgeTags > 0 and perl.length(#purgeTags) >= purgeFlag then
        for _, t in ipairs(purgeTags) do
            if t.IsProtobuf == nil then t.Table[t.TagID] = nil end
        end
        purgeTags = {}
    end
end

--------------------------------------------------------------------------------
-- Combine information from a list of info hashes
-- Unless Duplicates is enabled, first entry found takes priority
-- Inputs: 0) ExifTool object reference, 1-N) list of info hash references
-- Returns: Combined information hash reference
function ExifTool:CombineInfo(...)
    local combined = {}
    if perlTruthy(self.OPTIONS.Duplicates) then
        for i = 1, select('#', ...) do
            local info = select(i, ...)
            if type(info) == 'table' then
                for tag, v in pairs(info) do
                    combined[tag] = v
                end
            end
        end
    else
        local haveInfo = {}
        for i = 1, select('#', ...) do
            local info = select(i, ...)
            if type(info) == 'table' then
                for _, tag in ipairs(perl.keys(info)) do
                    local tagName = ExifTool.GetTagName(tag)
                    if not haveInfo[tagName] then
                        haveInfo[tagName] = 1
                        combined[tag] = info[tag]
                    end
                end
            end
        end
    end
    return combined
end

-- Convert tag names to values or variables in a string (upstream Writer.pl
-- InsertTagValues). Same aliasing rationale as ExifTool:SetNewValue below.
-- Inputs: 0) ExifTool object ref, 1) string with embedded tag names,
--         2) reference to list of found tags or undef to use FOUND_TAGS,
--         3) options, 4) document group name, 5) tag key cache
-- Returns: string with embedded tag values
function ExifTool:InsertTagValues(line, foundTags, opt, docGrp, cache)
    return ExifTool.DoAutoLoad('Image::ExifTool::InsertTagValues', self, line, foundTags, opt, docGrp, cache)
end

-- Add user-defined tags at run time (upstream Writer.pl AddUserDefinedTags;
-- the table name is the port's, e.g. 'lexiftool.ExifTool.Composite' for
-- upstream's 'Image::ExifTool::Composite', and %addTags a table)
function ExifTool.AddUserDefinedTags(tableName, addTags)
    return ExifTool.DoAutoLoad('Image::ExifTool::AddUserDefinedTags', tableName, addTags)
end

--------------------------------------------------------------------------------
-- Finish generating tags after extracting information from a file
-- Inputs: 0) ExifTool ref
-- Notes: The sequencing here is a bit tricky because tags from the main file
--        may be used in the names of alternate files, so we finish generating
--        all main file tags first (including all Composite tags which don't
--        rely on alternate files) before extracting tags from alternate files,
--        then we finish by generating the remaingin Composite tags.
function ExifTool:DoneExtract()
    -- extract information from alternate files if necessary
    -- generate ImageDataHash if requested
    -- (rawget: the member, not the method of that name)
    if rawget(self, 'ImageDataHash') then
        local digest = rawget(self, 'ImageDataHash'):hexdigest()
        -- (don't store empty digest)
        if not (digest == 'd41d8cd98f00b204e9800998ecf8427e' or
            digest == 'e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855' or
            digest == 'cf83e1357eefb8bdf1542850d66d8007d620e4050b5715dc83f4a921d36ce9ce47d0d13c5d85f2b0ff8318d2877eec2f63b931bd47417a81a538327af927da3e')
        then
            self:FoundTag('ImageDataHash', digest)
        end
    end
    -- generate Validate tag if requested
    if perlTruthy(self.OPTIONS.Validate) then
        require('lexiftool.Validate').FinishValidate(self, self.REQ_TAG_LOOKUP and self.REQ_TAG_LOOKUP.validate)
    end
    -- generate geolocation tags if requested
    if perlTruthy(self.OPTIONS.Geolocation) then
        local arg, defaults, tags, coord, ref, city, doneCity, both
        defaults, tags, coord, ref, city = {}, {}, {}, {}, {}
        for _, a in ipairs(perl.split('\\s*,\\s*', perl.str(self.OPTIONS.Geolocation))) do
            if lc(a) == 'both' then
                both = 1
            elseif a:sub(1, 1) ~= '$' then
                defaults[#defaults + 1] = a
            else
                tags[#tags + 1] = a:sub(2)  -- argument is a tag name
            end
        end
        if #tags == 0 then
            -- default tags to read if not specified
            tags = { 'GPSLatitude', 'GPSLongitude', 'GPSLatitudeRef', 'GPSLongitudeRef',
                     'GPSCoordinates', 'LocationShownGPSLatitude', 'LocationShownGPSLongitude',
                     'XMP:City', 'State', 'CountryCode', 'Country',
                     'IPTC:City', 'Province-State', 'Country-PrimaryLocationCode', 'Country-PrimaryLocationName',
                     'LocationShownCity', 'LocationShownProvinceState', 'LocationShownCountryCode', 'LocationShownCountryName' }
        end
        -- get information for specified tags
        local info = self:GetInfo(tags, { PrintConv = 0, Duplicates = 0 }) -- (returns tags in proper case)
        for _, tag in ipairs(tags) do
            local val = info[tag]
            if val ~= nil then
                self:VPrint(0, 'Found ' .. tag .. ' (' .. perl.str(val) .. ')\n')
                if tag:find('Coordinates') then
                    if not (coord[1] ~= nil and coord[2] ~= nil) then
                        coord = perl.split(' ', perl.str(val))
                    end
                else
                    local n = tag:find('Latitude') and 1 or (tag:find('Longitude') and 2 or nil)
                    if n then
                        if tag:match('Ref$') then
                            if not perlTruthy(ref[n]) then ref[n] = val end
                        else
                            if coord[n] == nil then coord[n] = val end
                        end
                    elseif tag:find('City') then
                        -- handle city tags (save info for first city found)
                        if #city > 0 then
                            doneCity = 1
                        else
                            city[#city + 1] = val
                        end
                    elseif #city > 0 then
                        if not doneCity then city[#city + 1] = val end
                    end
                end
            end
        end
        if coord[1] ~= nil and coord[2] ~= nil then
            if perlTruthy(ref[1]) and perl.num(coord[1], '>') > 0 and ref[1] == 'S' then coord[1] = -perl.num(coord[1]) end
            if perlTruthy(ref[2]) and perl.num(coord[2], '>') > 0 and ref[2] == 'W' then coord[2] = -perl.num(coord[2]) end
            arg = perl.join(',', coord)
        elseif #city > 0 then
            arg = perl.join(',', city)
        end
        if arg == nil then
            -- use specified default values if no tags found
            arg = perl.join(',', defaults)
            if arg == '1' then arg = nil end
            both = 1    -- use 'both' GPS and place names if provided
        end
        if perlTruthy(arg) then
            if both then arg = arg .. ',both' end
            arg = self:Encode(arg, 'UTF8')
            local Geolocation = require('lexiftool.Geolocation')
            Geolocation.init()  -- (the module's load-time statements)
            if perlTruthy(self.OPTIONS.Verbose) then
                if Geolocation.dbInfo then
                    print(io.stdout, 'Loaded ' .. Geolocation.dbInfo .. '\n')
                else
                    print(io.stdout, 'Error loading Geolocation.dat\n')
                end
            end
            local oldWarn = perl.SIG.__WARN__     -- (local $SIG{'__WARN__'})
            perl.SIG.__WARN__ = ExifTool.SetWarning
            ExifTool.evalWarning = nil
            self.OPTIONS.GeolocMulti = self.OPTIONS.Duplicates
            self:VPrint(0, "Geolocation arguments: '" .. arg .. "'\n")
            local cities, dist = Geolocation.Geolocate(arg, self.OPTIONS)
            self.OPTIONS.GeolocMulti = nil
            if cities and (#cities < 2 or dist or
                not perlTruthy(self:Warn('Multiple Geolocation cities are possible', 2)))
            then
                if #cities > 1 then
                    self:FoundTag('GeolocationWarning', 'Search matched ' .. #cities .. ' cities')
                end
                for ci, cityNum in ipairs(cities) do
                    if ci > 1 then
                        self.DOC_COUNT = (self.DOC_COUNT or 0) + 1
                        self.DOC_NUM = self.DOC_COUNT
                    end
                    local geo = table.pack(Geolocation.GetEntry(cityNum, self.OPTIONS.Lang))
                    self:FoundTag('GeolocationCity', geo[1])
                    if geo[2] and geo[2] ~= '' then self:FoundTag('GeolocationRegion', geo[2]) end
                    if geo[3] and geo[3] ~= '' then self:FoundTag('GeolocationSubregion', geo[3]) end
                    self:FoundTag('GeolocationCountryCode', geo[4])
                    if geo[5] and geo[5] ~= '' then self:FoundTag('GeolocationCountry', geo[5]) end
                    if geo[6] and geo[6] ~= '' then self:FoundTag('GeolocationTimeZone', geo[6]) end
                    self:FoundTag('GeolocationFeatureCode', geo[7])
                    if geo[11] and geo[11] ~= '' then self:FoundTag('GeolocationFeatureType', geo[11]) end
                    self:FoundTag('GeolocationPopulation', geo[8])
                    self:FoundTag('GeolocationPosition', geo[9] .. ' ' .. geo[10])
                    if dist then
                        self:FoundTag('GeolocationDistance', dist[1][1])
                        self:FoundTag('GeolocationBearing', dist[1][2])
                        table.remove(dist, 1)
                    end
                    if not perlTruthy(self.OPTIONS.Duplicates) then break end
                end
                self.DOC_NUM = nil
            elseif perlTruthy(ExifTool.evalWarning) then
                self:Warn(ExifTool.CleanWarning())
            end
            perl.SIG.__WARN__ = oldWarn
        end
    end
    -- generate tags for user-defined parameters that ended with '#'
    if next(self.OPTIONS.UserParam or {}) then
        local doMsg = self.OPTIONS.Verbose
        local table_ = ExifTool.GetTagTable('lexiftool.ExifTool.UserParam')
        local names = {}
        for k in pairs(self.OPTIONS.UserParam) do names[#names + 1] = k end
        tsort(names)
        for _, param in ipairs(names) do
            if perl.isMatch(param, '#$') then
                if perlTruthy(doMsg) then self:VPrint(0, "UserParam tags:\n"); doMsg = nil end
                -- normalize case of user param to match existing tag
                local lcName = lc(table_[param].Name)
                for key in pairs(self.VALUE) do if lc(key) == lcName then table_[param].Name = key; break end end
                self:HandleTag(table_, param, self.OPTIONS.UserParam[param])
            end
        end
    end
    if perlTruthy(self.OPTIONS.Composite) and (not perlTruthy(self.OPTIONS.FastScan) or perl.num(self.OPTIONS.FastScan) < 5) then
        -- build all composite tags except those requiring tags from alternate files
        self:BuildCompositeTags()
    end
    local g8s = {}
    for g8 in pairs(self.ALT_EXIFTOOL or {}) do g8s[#g8s + 1] = g8 end
    tsort(g8s)
    for _, g8 in ipairs(g8s) do
        local altExifTool = self.ALT_EXIFTOOL[g8]
        if not altExifTool.DID_EXTRACT then -- avoid extracting twice
            altExifTool.OPTIONS = self.OPTIONS
            altExifTool.GLOBAL_TIME_OFFSET = self.GLOBAL_TIME_OFFSET
            altExifTool.REQ_TAG_LOOKUP = self.REQ_TAG_LOOKUP
            altExifTool.ReqTagAlreadySet = 1
            local fileName = altExifTool.ALT_FILE
            -- allow tags from the main file to be used in the alternate file names
            -- (eg. -file1 '$originalfilename')
            if fileName:find('%$') then
                fileName = self:InsertTagValues(fileName, nil, 'Warn')
            end
            if fileName then
                altExifTool:ExtractInfo(fileName)
                local err = altExifTool.VALUE.Error
                if err then self:Warn(err .. ' "' .. fileName .. '"') end
                -- set family 8 group name for all tags
                for tag in pairs(altExifTool.VALUE) do
                    local ex = altExifTool.TAG_EXTRA[tag]
                    if not ex then ex = {} altExifTool.TAG_EXTRA[tag] = ex end
                    ex.G8 = g8
                end
                -- prepare our sorted list of found tags
                altExifTool.FoundTags = altExifTool:SetFoundTags()
                altExifTool.DID_EXTRACT = 1
            end
        end
    end
    -- if necessary, build composite tags that rely on tags from alternate files
    if self.DoAltComposite then self:BuildCompositeTags(1) end
end

--------------------------------------------------------------------------------
-- Get tag table name
-- Inputs: 0) ExifTool object reference, 1) tag key
-- Returns: Table name if available, otherwise ''
-- (SHORT_NAME carries upstream's spelling, 'Exif::Main' -- see SetupTagTable)
function ExifTool:GetTableName(tag)
    local tagInfo = self.TAG_INFO[tag]
    if not tagInfo then return '' end
    -- (Perl reads $$tagInfo{Table}{SHORT_NAME} as undef for a tag without a
    --  Table; Lua would raise on the nil index)
    local tbl = tagInfo.Table
    return tbl and tbl.SHORT_NAME
end

--------------------------------------------------------------------------------
-- Get tag index number
-- Inputs: 0) ExifTool object reference, 1) tag key
-- Returns: Table index number, or undefined if this tag isn't indexed
function ExifTool:GetTagIndex(tag)
    local tagInfo = self.TAG_INFO[tag]
    if not tagInfo then return nil end
    return tagInfo.Index
end

--------------------------------------------------------------------------------
-- Find value for specified tag
-- Inputs: 0) ExifTool ref, 1) tag name, 2) tag group (family 1)
-- Returns: value or undef
function ExifTool:FindValue(tag, grp)
    local i, val
    local value = self.VALUE
    i = 0
    while true do
        local key = tag .. (i ~= 0 and ' (' .. i .. ')' or '')
        if value[key] == nil then break end
        if self:GetGroup(key, 1) == grp then
            val = value[key]
            break
        end
        i = i + 1
    end
    return val
end

--------------------------------------------------------------------------------
-- Get tag key for next existing tag
-- Inputs: 0) ExifTool ref, 1) tag key or case-sensitive tag name
-- Returns: Key of next existing tag, or undef if no more
-- Notes: This routine is provided for iterating through duplicate tags in the
--        ValueConv of Composite tags.
function ExifTool:NextTagKey(tag)
    local n = perl.matches(tag, [[ \((\d+)\)$]])  -- ($tag =~ s/ \((\d+)\)$//)
    local i = 1
    if n then
        tag = perl.subst(tag, [[ \((\d+)\)$]], '')
        i = n + 1
    end
    tag = tag .. ' (' .. perl.str(i) .. ')'
    if self.VALUE[tag] ~= nil then return tag end
    return nil
end

--------------------------------------------------------------------------------
-- Does a string contain valid UTF-8 characters?
-- Inputs: 0) string reference, 1) true to allow last character to be truncated
-- Returns: 0=regular ASCII, -1=invalid UTF-8, 1=valid UTF-8 with maximum 16-bit
--          wide characters, 2=valid UTF-8 requiring 32-bit wide characters
-- Notes: Changes current string position
-- (see http://www.fileformat.info/info/unicode/utf8.htm for help understanding this)
-- (port: takes the string itself -- or a carray -- instead of a reference; the
--  string position is the local `pos`, Perl's pos($$strPt))
-- (the `\G([\x80-\xbf]{$n})` match for the n = 1..3 continuation bytes, one
--  literal pattern per count so each stays in the pattern cache)
utf8Cont = { [[\G([\x80-\xbf]{1})]], [[\G([\x80-\xbf]{2})]], [[\G([\x80-\xbf]{3})]] }
function ExifTool.IsUTF8(strPt, trunc)
    local c, pos = perl.matches(strPt, [=[([\x80-\xff])]=], 0) -- start at beginning of string
    if not c then return 0 end
    local rtnVal = 1
    while true do
        local ch = perl.ord(c)
        -- minimum lead byte for 2-byte sequence is 0xc2 (overlong sequences
        -- not allowed), 0xf8-0xfd are restricted by RFC 3629 (no 5 or 6 byte
        -- sequences), and 0xfe and 0xff are not valid in UTF-8 strings
        if ch < 0xc2 or ch >= 0xf8 then return -1 end
        -- determine number of bytes remaining in sequence
        local n
        if ch < 0xe0 then
            n = 1
        elseif ch < 0xf0 then
            n = 2
        else
            n = 3
            -- character code is greater than 0xffff if more than 2 extra bytes
            -- were required in the UTF-8 character
            rtnVal = 2
        end
        local p = pos
        c, pos = perl.matches(strPt, utf8Cont[n], p)
        if not c then
            if trunc and p + n > perl.length(strPt) then return rtnVal end
            return -1
        end
        -- the following is ref https://www.cl.cam.ac.uk/%7Emgk25/ucs/utf8_check.c
        if n == 2 then
            if (ch == 0xe0 and (perl.ord(c) & 0xe0) == 0x80) or
               (ch == 0xed and (perl.ord(c) & 0xe0) == 0xa0) or
               (ch == 0xef and perl.ord(c) == 0xbf and
                  (perl.ord(substr(c, 1)) & 0xfe) == 0xbe) then
                return -1
            end
        else
            if (ch == 0xf0 and (perl.ord(c) & 0xf0) == 0x80) or
               (ch == 0xf4 and perl.ord(c) > 0x8f) or ch > 0xf4 then
                return -1
            end
        end
        c, pos = perl.matches(strPt, [=[([\x80-\xff])]=], pos)
        if not c then break end
    end
    return rtnVal
end

--------------------------------------------------------------------------------
-- Split file name into directory and name parts
-- Inptus: 0) file name
-- Returns: 0) directory, 1) filename
function ExifTool.SplitFileName(file)
    local dir, name
    local ok, File_Basename = perl.evalRequire('File::Basename')
    if ok then
        dir = File_Basename.dirname(file)
        name = File_Basename.basename(file)
    else
        name = perl.tr(file, [[\\]], '/')
        -- remove path
        local m1 = perl.matches(name, [[(.*)/]])
        if m1 then
            name = perl.subst(name, [[(.*)/]], '')
            dir = #m1 > 0 and m1 or '/'
        else
            dir = '.'
        end
    end
    return dir, name
end
function ExifTool:EncodeFileName(file, force)
    if file == '-' then return 0, file end   -- special case for stdin pipe
    local enc = self.OPTIONS.CharsetFileName
    local hasSpecialChars
    if perl.isMatch(file, [=[[\x80-\xff]]=]) then
        hasSpecialChars = 1
        if not perlTruthy(enc) and perl.osname() == 'MSWin32' then
            if ExifTool.IsUTF8(file) < 0 then
                if enc == nil then self:Warn('FileName encoding must be specified') end
                return 0, file
            else
                enc = 'UTF8'  -- assume UTF8
            end
        end
    end
    if hasSpecialChars or perlTruthy(force) or perlTruthy(self.OPTIONS.WindowsLongPath) or perlTruthy(self.OPTIONS.WindowsWideFile) then
        if not perlTruthy(enc) then enc = 'UTF8' end
        if perl.osname() == 'MSWin32' then
            local oldWarn = perl.SIG.__WARN__     -- (local $SIG{'__WARN__'})
            perl.SIG.__WARN__ = ExifTool.SetWarning
            local ok
            ok, Win32API_File = perl.evalRequire('Win32API::File')
            if ok then
                if perlTruthy(self.OPTIONS.WindowsLongPath) then file = self:WindowsLongPath(file) end
                -- recode as UTF-16LE and add null terminator
                -- (port: as UTF-8, see above)
                file = self:Decode(file, enc, nil, 'UTF8')
                perl.SIG.__WARN__ = oldWarn
                return 1, file
            end
            self:Warn('Install Win32API::File for Windows wide/long file name support')
            perl.SIG.__WARN__ = oldWarn
        elseif enc ~= 'UTF8' then
            -- recode as UTF-8 for other platforms if necessary
            file = self:Decode(file, enc, nil, 'UTF8')
        end
    end
    return 0, file
end

--------------------------------------------------------------------------------
-- Rebuild a path as an absolute long path to be usable in Windows system calls
-- Inputs: 0) ExifTool ref, 1) path string (CharsetFileName)
-- Returns: normalized long path (CharsetFileName)
-- Note: this should only be called for Windows systems
-- References:
-- - https://learn.microsoft.com/en-us/dotnet/standard/io/file-path-formats
-- - https://learn.microsoft.com/en-us/windows/win32/fileio/maximum-file-path-limitation
-- GetFullPathName supported by Windows XP and later. It handles:
-- full path names                EG: c:\foto\sub\abc.jpg
-- relative                       EG: .\abc.jpg,  ..\abc.jpg
-- full UNC paths                 EG: \\server\share\abc.jpg
-- relative UNC paths             EG: .\abc.jpg,  ..\abc.jpg
-- Dos device paths               EG: \\.\c:\fotoabc.jpg
-- relative path on other drives  EG: z:abc.jpg (working dir on z: z:\foto called from c:\foto)
-- Wide chars                     EG: Chars that need UTF8.
-- (port: Win32::API's GetFullPathNameW is lexiftool.sys.get_full_path_name,
--  the same call made natively)
function ExifTool:WindowsLongPath(path)
    local debug = self.OPTIONS.Debug
    local out = self.OPTIONS.TextOut
    local suffix = ''
    local longPath

    -- remove common suffixes to make cache more effective
    local found, sfx = perl.isMatch(path, [[(_original|_exiftool_tmp|:Zone\.Identifier)$]])
    if found then
        path = perl.subst(path, [[(_original|_exiftool_tmp|:Zone\.Identifier)$]], '')
        suffix = sfx
        if #path == 0 or perl.isMatch(path, [=[[:./\\]$]=]) then
            -- don't remove suffix if it could be the whole file name
            path = path .. suffix
            suffix = ''
        end
    end
    if self.LONG_PATH_IN ~= nil and self.LONG_PATH_IN == path then return self.LONG_PATH_OUT .. suffix end

    if perlTruthy(debug) then print(out, 'WindowsLongPath input : ' .. path .. suffix .. '\n') end

    repeat -- (cheap goto)
        longPath = perl.tr(path, '/', [[\\]]) -- convert slashes to backslashes
        if perl.isMatch(longPath, [[^\\\\\?\\]]) then break end   -- already a device path in the format we want

        if not perlTruthy(k32GetFullPathName) then  -- need to import (once) GetFullPathNameW
            if k32GetFullPathName ~= nil then break end
            k32GetFullPathName = sys.get_full_path_name -- lexiftool.sys, native
            if not k32GetFullPathName then
                k32GetFullPathName = 0
                self:Warn('Install Win32::API to use WindowsLongPath option')
                break
            end
        end
        local enc = perlTruthy(self.OPTIONS.CharsetFileName) and self.OPTIONS.CharsetFileName or 'UTF8'
        local encPath = longPath -- lexiftool.sys takes and returns UTF-8
        if enc ~= 'UTF8' then encPath = self:Decode(longPath, enc, nil, 'UTF8') end
        local fullPath = k32GetFullPathName(encPath)
        if not fullPath then break end  -- (port: a failed call returns nil; upstream decodes the empty buffer)
        longPath = enc ~= 'UTF8' and self:Decode(fullPath, 'UTF8', nil, enc) or fullPath

        if #longPath <= 247 - #suffix then break end

        if perl.isMatch(longPath, [[^\\\\]]) then
            longPath = '\\\\?\\UNC' .. substr(longPath, 1)
        else
            longPath = '\\\\?\\' .. longPath
        end
    until true
    -- this may be called repeatedly for the same file file (exists, stat, open),
    -- so cache the last return value (without any of the suffixes that we use)
    self.LONG_PATH_IN = path
    self.LONG_PATH_OUT = longPath
    if perlTruthy(debug) then print(out, 'WindowsLongPath return: ' .. longPath .. suffix .. '\n') end
    return longPath .. suffix
end

--------------------------------------------------------------------------------
-- Modified perl open() routine to properly handle special characters in file names
-- Inputs: 0) ExifTool ref, 1) filehandle, 2) filename,
--         3) mode: '<' or undef = read, '>' = write, '+<' = update
-- Returns: true on success
-- Note: Must call like "$et->Open(\*FH,$file)", not "$et->Open(FH,$file)" to avoid
--       "unopened filehandle" errors due to a change in scope of the filehandle
-- (port: the filehandle is a glob table, `local FH = { }` for Perl's *FH,
--  and `$et->Open(\*FH, $file)` is `et:Open(FH, file)`: Open puts the open
--  Lua file into FH.IO, Perl's *FH{IO}. Win32API::File is the table of
--  lexiftool.sys calls below.)
function ExifTool:Open(fh, file, mode)

    file = perl.subst(file, [[^([\s&])]], './$1') -- protect leading whitespace or ampersand
    -- default to read mode ('<') unless input is a trusted pipe
    if not perlTruthy(mode) then mode = (perl.isMatch(file, [[\|$]]) and perlTruthy(self.TRUST_PIPE)) and '' or '<' end
    self.TRUST_PIPE = nil
    if perlTruthy(mode) then
        local wide
        wide, file = self:EncodeFileName(file)
        if perlTruthy(wide) then
            -- handle Windows Unicode file name
            local access, create
            if mode == '>' or mode == '>>' then
                access  = Win32API_File.GENERIC_WRITE
                if mode == '>>' then
                    access = access | Win32API_File.FILE_APPEND_DATA
                    create  = Win32API_File.OPEN_ALWAYS
                else
                    create  = Win32API_File.CREATE_ALWAYS
                end
            else
                access  = Win32API_File.GENERIC_READ
                if mode == '+<' then access = access | Win32API_File.GENERIC_WRITE end -- update
                create  = Win32API_File.OPEN_EXISTING
            end
            local share = 0
            if access & Win32API_File.GENERIC_WRITE == 0 then
                share = Win32API_File.FILE_SHARE_READ | Win32API_File.FILE_SHARE_WRITE
            end
            local wh = Win32API_File.CreateFileW(file, access, share, {}, create, 0, {})
            if not wh then return nil end
            local fd = Win32API_File.OsFHandleOpenFd(wh, 0)
            if fd == nil or fd < 0 then
                Win32API_File.CloseHandle(wh)
                return nil
            end
            file = '&=' .. fd    -- specify file by descriptor
        else
            -- add leading space to protect against leading characters like '>'
            -- in file name, and trailing "\0" to protect trailing spaces
            file = ' ' .. file .. '\0'
        end
    end
    return perl.open(fh, mode .. file)
end

--------------------------------------------------------------------------------
-- Check to see if a file exists (with Windows Unicode support)
-- Inputs: 0) ExifTool ref, 1) file name, 2) flag if we are writing this file
-- Returns: true if file exists
-- (Lua: returns true/false, since a Perl 0 would be true in Lua)
function ExifTool:Exists(file, writing)

    local wide
    wide, file = self:EncodeFileName(file)
    if perlTruthy(wide) then
        local wh = Win32API_File.CreateFileW(file,
                        Win32API_File.GENERIC_READ,
                        Win32API_File.FILE_SHARE_READ, {},
                        Win32API_File.OPEN_EXISTING, 0, {})
        if not wh then return false end
        Win32API_File.CloseHandle(wh)
    elseif perlTruthy(writing) then
        -- (named pipes already exist, but we pretend that they don't
        --  so we will be able to write them, so test for pipe with -p)
        return (perl.filetest('e', file) or perl.filetest('l', file)) and not perl.filetest('p', file)
    else
        return perl.filetest('e', file)
    end
    return true
end

--------------------------------------------------------------------------------
-- Return true if file is a directory (with Windows Unicode support)
-- Inputs: 0) ExifTool ref, 1) file name
-- Returns: true if file is a directory (false if file isn't, or doesn't exist)
function ExifTool.IsDirectory(et, file)
    local wide
    wide, file = et:EncodeFileName(file)
    if perlTruthy(wide) then
        local attrs = Win32API_File.GetFileAttributesW(file)
        local dirBit = Win32API_File.FILE_ATTRIBUTE_DIRECTORY or 0
        if attrs and attrs ~= 0xffffffff and attrs & dirBit ~= 0 then return true end
    else
        return perl.filetest('d', file)
    end
    return false
end

--------------------------------------------------------------------------------
-- Create directory for specified file
-- Inputs: 0) ExifTool ref, 1) complete file name including path
-- Returns: '' = directory created, undef = nothing done, otherwise error string
-- (port: Win32::API's CreateDirectoryW is lexiftool.sys.mkdir, the same
--  call made natively)
function ExifTool:CreateDirectory(file)
    local err, dir
    dir = perl.subst(file, '[^/]*$', '')  -- remove filename from path specification
    if perlTruthy(dir) and not self:IsDirectory(dir) then
        local parts = perl.split('/', dir)
        dir = ''
        for _, part in ipairs(parts) do
            dir = dir .. part
            if #part > 0 and not self:IsDirectory(dir) and
                -- don't try to create a network drive root directory
                not (ExifTool.IsPC() and perl.isMatch(dir, '^//[^/]*$'))
            then
                local success
                -- create directory since it doesn't exist
                local d2 = dir -- (must make a copy in case EncodeFileName recodes it)
                local wide
                wide, d2 = self:EncodeFileName(d2)
                if perlTruthy(wide) then
                    -- handle Windows Unicode directory names
                    if k32CreateDir == nil then
                        if not perl.evalRequire('Win32::API') then
                            err = 'Install Win32::API to create directories with Unicode names'
                            break
                        end
                        k32CreateDir = sys.mkdir   -- (Win32::API->new('KERNEL32', 'CreateDirectoryW', 'PP', 'I'))
                        if not k32CreateDir then
                            k32CreateDir = false
                            -- give this error once, then just "Error creating" for subsequent attempts
                            return 'Error loading Win32::API CreateDirectoryW'
                        end
                    end
                    if k32CreateDir then success = k32CreateDir(d2, 0) end
                else
                    success = perl.mkdir(d2, 511)  -- (0777)
                end
                if not success then err = 'Error creating directory ' .. dir break end
                err = ''
            end
            dir = dir .. '/'
        end
    end
    return err
end

--------------------------------------------------------------------------------
-- Get file times (Unix seconds since the epoch)
-- Inputs: 0) ExifTool ref, 1) file name or ref
-- Returns: 0) access time, 1) modification time, 2) creation time (or undefs on error)
-- (Lua: a ref is an open Lua file. Win32::API's GetFileTime is
--  lexiftool.sys.get_file_time, which takes the open file -- the
--  GetOsFHandle step -- and returns the FILETIME structs.)
function ExifTool:GetFileTime(file)
    local FH = { }  -- (port: local *FH, closed where upstream's goes out of scope)

    -- open file by name if necessary
    if perl.ref(file) == '' then
        if not self:Open(FH, file) then
            if self:IsDirectory(file) then
                local st = perl.stat(file)
                local rtn = { st and st.atime, st and st.mtime, st and st.ctime }
                if rtn[1] ~= nil then return rtn[1], rtn[2], rtn[3] end
            end
            self:Warn("GetFileTime error for '" .. perl.str(file) .. "'")
            return
        end
        file = FH.IO  -- (not \*FH, so *FH will be kept open until $file goes out of scope)
    end
    -- (port: close *FH on every return below, as its going out of scope does;
    --  STDIN, which Open gives for '-', stays open)
    local function closeFH(...)
        if FH.IO and FH.IO ~= io.stdin then FH.IO:close() end
        return ...
    end
    -- on Windows, try to work around incorrect file times when daylight saving time is in effect
    if perl.osname() == 'MSWin32' then
        if not perl.evalRequire('Win32::API') then
            self:Warn('Install Win32::API for proper handling of Windows file times', 1)
        elseif not perl.evalRequire('Win32API::File') then
            self:Warn('Install Win32API::File for proper handling of Windows file times', 1)
        else
            -- get Win32 handle, needed for GetFileTime
            local win32Handle = io.type(file) == 'file' and file
            if not win32Handle then
                self:Warn("Win32API::File::GetOsFHandle returned invalid handle")
                return closeFH()
            end
            -- get FILETIME structs
            local atime, mtime, ctime
            atime = pack('LL', 0, 0); mtime = atime; ctime = atime
            if not k32GetFileTime then
                if k32GetFileTime ~= nil then return closeFH() end
                k32GetFileTime = sys.get_file_time  -- (Win32::API->new('KERNEL32', 'GetFileTime', 'NPPP', 'I'))
                if not k32GetFileTime then
                    self:Warn('Error loading Win32::API GetFileTime')
                    k32GetFileTime = false
                    return closeFH()
                end
            end
            local ok, c, a, m = k32GetFileTime(win32Handle, ctime, atime, mtime)
            if not ok then
                -- (lexiftool.sys: nil, the error text and Win32::GetLastError())
                self:Warn("Win32::API GetFileTime returned " .. perl.str(a))
                return closeFH()
            end
            ctime, atime, mtime = c, a, m
            -- convert FILETIME structs to Unix seconds
            local times = { atime, mtime, ctime }
            for i, time in ipairs(times) do
                local lo, hi = unpack_('LL', time) -- unpack FILETIME struct
                -- FILETIME is in 100 ns intervals since 0:00 UTC Jan 1, 1601
                -- (89 leap years between 1601 and 1970)
                times[i] = (hi * 4294967296 + lo) * 1e-7 - (((1970-1601)*365+89)*24*3600)
            end
            return closeFH(times[1], times[2], times[3])
        end
    end
    -- other os (or Windows fallback)
    local st = perl.stat(file)
    if not st then return closeFH() end
    return closeFH(st.atime, st.mtime, st.ctime)
end

--------------------------------------------------------------------------------
-- Set file times (Unix seconds since the epoch)
-- (upstream AUTOLOADs it from Writer.pl; the body is in Writer.lua)
function ExifTool:SetFileTime(file, atime, mtime, ctime, noWarn)
    return ExifTool.DoAutoLoad('Image::ExifTool::SetFileTime', self, file, atime, mtime, ctime, noWarn)
end

-- Inputs: 0) ExifTool ref, 1) tag name
-- Returns: true if SetNewValue was called for this tag (even to delete it)
function ExifTool:IsNewValueSet(tag)
    for _, tagInfo in ipairs(require('lexiftool.TagLookup').FindTagInfo(tag)) do
        if self.NEW_VALUE and self.NEW_VALUE[tagInfo] then return true end
    end
    return false
end

--------------------------------------------------------------------------------
-- Parse function arguments and set member variables accordingly
-- Inputs: Same as ImageInfo()
-- - sets REQUESTED_TAGS, REQ_TAG_LOOKUP, IO_TAG_LIST, FILENAME, RAF, OPTIONS
-- (Perl tells the arguments apart by their reference type, and so does this
--  port through perl.ref: a tag list is a table with a [1] entry -- or an
--  empty one --, an options hash any other table, a scalar reference
--  { ref = 'SCALAR', value = DATA }, a file handle a Lua file (GLOB), a
--  RandomAccess object a table with that metatable.)
function ExifTool:ParseArguments(...)
    local options = self.OPTIONS
    local oldGroupOpts = perl.grep('^Group', perl.keys(self.OPTIONS))
    local exclude, wasExcludeOpt = { }, nil

    self.REQUESTED_TAGS  = { }
    if not self.ReqTagAlreadySet then self.REQ_TAG_LOOKUP  = { } end
    self.EXCL_TAG_LOOKUP = { }
    self.IO_TAG_LIST = nil
    self.EXCL_XMP_LOOKUP = nil

    -- handle our input arguments
    for n = 1, select('#', ...) do
        local arg = select(n, ...)
        -- (UNIVERSAL::isa($arg, 'File::RandomAccess') before the reference
        --  types: perl.ref takes the object for a HASH)
        local ref = getmetatable(arg) == RandomAccess and 'File::RandomAccess' or perl.ref(arg)
        if ref ~= '' then
            if ref == 'ARRAY' then
                self.IO_TAG_LIST = arg
                for _, t in ipairs(arg) do
                    local excl = perl.matches(t, '^-(.*)')
                    if excl then
                        perl.push(exclude, excl)
                    else
                        perl.push(self.REQUESTED_TAGS, t)
                    end
                end
            elseif ref == 'HASH' then
                for _, opt in ipairs(perl.keys(arg)) do
                    -- a single new group option overrides all old group options
                    if #oldGroupOpts > 0 and perl.isMatch(opt, '^Group') then
                        for _, g in ipairs(oldGroupOpts) do
                            options[g] = nil
                        end
                        oldGroupOpts = { }
                    end
                    self:Options(opt, arg[opt])
                    if opt == 'Exclude' then wasExcludeOpt = 1 end
                end
            elseif ref == 'SCALAR' or ref == 'GLOB' then
                if self.RAF == nil then
                    -- convert image data from UTF-8 to character stream if necessary
                    -- (patches RHEL 3 UTF8 LANG problem)
                    -- (a Lua string is bytes without a UTF-8 flag: nothing to
                    --  convert, so no repacking by hand either)
                    self.RAF = RandomAccess:new(arg)
                    -- set filename to empty string to indicate that
                    -- we have a file but we didn't open it
                    self.FILENAME = ''
                end
            elseif ref == 'File::RandomAccess' then
                self.RAF = arg
                self.FILENAME = ''
            else
                perl.warn("Don't understand ImageInfo argument " .. perl.str(arg) .. "\n")
            end
        elseif self.FILENAME ~= nil then
            local excl = perl.matches(arg, '^-(.*)')
            if excl then
                perl.push(exclude, excl)
            else
                perl.push(self.REQUESTED_TAGS, arg)
            end
        else
            self.FILENAME = arg
        end
    end
    -- add additional requested tags to lookup
    if options.RequestTags then
        for _, t in ipairs(options.RequestTags) do self.REQ_TAG_LOOKUP[t] = 1 end
    end
    -- expand shortcuts in tag arguments if provided
    if #self.REQUESTED_TAGS > 0 then
        ExifTool.ExpandShortcuts(self.REQUESTED_TAGS)
        -- initialize lookup for requested tags
        for _, t in ipairs(self.REQUESTED_TAGS) do
            local ok, grp, name = perl.isMatch(t, [[^(.*:)?([-\w?*]*)#?$]])
            if ok then
                if perlTruthy(name) then self.REQ_TAG_LOOKUP[lc(name)] = 1 end
                if perlTruthy(grp) then
                    for _, g in ipairs(perl.split(':', grp)) do self.REQ_TAG_LOOKUP[lc(g) .. ':'] = 1 end
                end
            end
        end
    end
    if #exclude > 0 or wasExcludeOpt then
        -- must add existing excluded tags
        if options.Exclude then perl.push(exclude, table.unpack(options.Exclude)) end
        options.Exclude = exclude
        -- expand shortcuts in new exclude list
        ExifTool.ExpandShortcuts(options.Exclude, 1) -- (also remove '#' suffix)
    end
    -- generate lookup for excluded tags
    if options.Exclude then
        for _, e in ipairs(options.Exclude) do
            local name = perl.matches(e, [[([-\w]+)#?$]])
            if name then self.EXCL_TAG_LOOKUP[lc(name)] = 1 end
            local xmp = perl.matches(e, [[(?i)(xmp-.*:[-\w]+)#?]])
            if xmp then
                if not self.EXCL_XMP_LOOKUP then self.EXCL_XMP_LOOKUP = { } end
                self.EXCL_XMP_LOOKUP[lc(xmp)] = 1
            end
        end
        -- exclude list is used only for EXCL_TAG_LOOKUP when TAGS_FROM_FILE is set
        if self.TAGS_FROM_FILE then options.Exclude = nil end
    end
end

--------------------------------------------------------------------------------
-- Does group name match the tag ID?
-- Inputs: 0) tag ID, 1) group name (with "ID-" removed)
-- Returns: true on success
function ExifTool.IsSameID(id, grp)
    id = perl.str(id)
    while true do
        if grp == id then return 1 end    -- decimal ID's or raw ID's
        if perl.matches(id, [[^\d+$]]) then -- numerical numerical ID's may be in hex
            if perl.matches(grp, [[^0x0*]]) then
                grp = perl.subst(grp, [[^0x0*]], '')
                if grp == sprintf('%x', id) then return 1 end
            end
        else                        -- other ID's may conform to ExifTool group name conventions
            local tmp = perl.subst(id, [[([^-_A-Za-z0-9])]],
                function(c) return sprintf('%.2x', c:byte()) end, 'g')
            if tmp ~= id and grp == tmp then return 1 end
        end
        if not perl.matches(id, [[-]]) then break end
        id = perl.subst(id, [[-.*]], '') -- remove language code if it exists
    end
    return 0
end

--------------------------------------------------------------------------------
-- Get list of tags in specified group
-- Inputs: 0) ExifTool ref, 1) group spec (case insensitive), 2) tag key or reference to list of tag keys
-- Returns: list of matching tags in list context, or first match in scalar context
-- Notes: Group spec may contain multiple groups separated by colons, each
--        possibly with a leading family number
-- (port: Lua has no wantarray -- a true 3rd argument asks for the list,
--  otherwise the first match is returned. The parsed spec is kept per spec
--  string in groupSpecs: it depends on the string alone, and
--  BuildCompositeTags asks once per qualified Require/Desire and file. A
--  group name is matched as upstream's regex /^$grp$/i, by plain comparison
--  where it has no regex metacharacter)
groupSpecs = { }
local groupFind = require('lexiftool.util').groupFind  -- (the loop over a tag's groups)
local tagKeyGrep = require('lexiftool.util').tagKeyGrep  -- (SetFoundTags's loop over the keys)
function ExifTool:GroupMatches(group, tagList, wantarray)
    if type(tagList) ~= 'table' then tagList = { tagList } end
    -- (port: an empty list matches nothing -- the result of the loop below
    --  without running it; the group string is parsed on the next call
    --  with tags.  Most calls from BuildCompositeTags have no tags.
    --  A group that is not a string still takes the
    --  full path, for the warnings of split.)
    if tagList[1] == nil and type(group) == 'string' then
        if wantarray then return { } end
        return nil
    end
    local matches = { }
    local spec = groupSpecs[group]
    if not spec then
        -- check each group name individually (eg. "Author:1IPTC")
        local grps = perl.split(':', group)
        local fmys = { }
        local isRe = { }    -- (port: the group names to match as a regex)
        for g = 1, #grps do
            local m, num, id = perl.isMatch(grps[g], [[(?i)^(\d*)(id-)?]])
            if m then
                grps[g] = perl.subst(grps[g], [[(?i)^(\d*)(id-)?]], '')
                if #num > 0 then fmys[g] = tonumber(num) end
                if perlTruthy(id) then
                    fmys[g] = 7
                    goto next   -- (don't convert tag ID's to lower case)
                end
            end
            grps[g] = lc(grps[g])
            if grps[g] == 'copy0' then grps[g] = '' end -- accept 'Copy0' for primary tag
            isRe[g] = perl.isMatch(grps[g], [=[[\\^$.|?*+()\[\]{}]]=])
            ::next::
        end
        spec = { grps, fmys, isRe }
        groupSpecs[group] = spec
    end
    local grps, fmys, isRe = spec[1], spec[2], spec[3]
    for _, tag in ipairs(tagList) do
        local groups = self:GetGroup(tag, -1)
        local g = 1
        while g <= #grps do
            local grp = grps[g]
            if grp == '*' or grp == 'all' then goto next end
            do
                local f = fmys[g]
                if f ~= nil then
                    if groups[f] == nil then break end
                    if f == 7 then
                        if perlTruthy(ExifTool.IsSameID(self:GetTagID(tag), grp)) then goto next end
                    else
                        if grp == lc(groups[f]) then goto next end
                    end
                    break
                else
                    local found     -- (grep /^$grp$/i, @groups)
                    if isRe[g] then
                        for i = 0, #groups do
                            local group_ = groups[i]
                            if group_ ~= nil then
                                found = perl.isMatchDyn(group_, '(?i)^' .. grp .. '$')
                                if found then break end
                            end
                        end
                    else
                        -- (port: util.groupFind of lexiftool.util runs these lines
                        --  in C: WritePDF's ImageInfo matches a few hundred tags
                        --  against 'PDF')
                        -- for i = 0, #groups do
                        --     local group_ = groups[i]
                        --     if group_ ~= nil then
                        --         found = lc(group_) == grp
                        --         if found then break end
                        --     end
                        -- end
                        found = groupFind(groups, grp, lc)
                    end
                    if not found then break end
                end
            end
            ::next::
            g = g + 1
        end
        if g > #grps then
            if not wantarray then return tag end
            perl.push(matches, tag)
        end
    end
    if wantarray then return matches end
    return matches[1]
end

--------------------------------------------------------------------------------
-- Remove specified tags from returned tag list, updating indices in other lists
-- Inputs: 0) tag list ref, 1) index list ref, 2) index list ref, 3) hash ref,
--         4) true to include tags from hash instead of excluding
-- Returns: nothing, but updates input lists
-- (upstream replaces the caller's list through `$_[0]`; Lua has no aliased
--  arguments, so the filtered list is returned instead, and the two index
--  lists -- 0-based like upstream's -- are updated in place)
function ExifTool.RemoveTagsFromList(tags, list1, list2, exclude, inv)
    local filteredTags = {}
    local function xor(a, b) return (a and not b) or (b and not a) end

    if #list1 > 0 or #list2 > 0 then
        for i = #tags - 1, 0, -1 do
            local tag = tags[i + 1]
            if xor(exclude[tag] ~= nil, inv) then
                -- remove index of excluded tag from each list
                for _, list in ipairs({ list1, list2 }) do
                    local new = {}
                    for _, x in ipairs(list) do
                        if x < i then
                            new[#new + 1] = x
                        elseif x ~= i then
                            new[#new + 1] = x - 1
                        end
                    end
                    for k = #list, 1, -1 do list[k] = nil end
                    for k, x in ipairs(new) do list[k] = x end
                end
            else
                table.insert(filteredTags, 1, tag)
            end
        end
    else
        for _, tag in ipairs(tags) do
            if not xor(exclude[tag] ~= nil, inv) then filteredTags[#filteredTags + 1] = tag end
        end
    end
    return filteredTags     -- update tag list
end

--------------------------------------------------------------------------------
-- Copy tags from alternate input file
-- Inputs: 0) ExifTool ref, 1) family 8 group, 2) list ref for tag keys to copy
-- - updates tag key list to match keys newly added to self
function ExifTool:CopyAltInfo(g8, tags)
    local num = g8:match('(%d+)')
    if not num then return end
    local et = self.ALT_EXIFTOOL[g8]
    if not et then return end
    local altOrder = (num + 1) * 100000   -- increment file order
    for i, tag in ipairs(tags) do
        local vtag = perl.subst(tag, '( |$)', ' #[' .. g8 .. ']')
        if self.VALUE[vtag] == nil then
            self.VALUE[vtag] = et.VALUE[tag]
            tagCaseInsert(self.VALUE, vtag)
            self.TAG_INFO[vtag] = et.TAG_INFO[tag]
            self.TAG_EXTRA[vtag] = et.TAG_EXTRA[tag] or {}
            self.FILE_ORDER[vtag] = (et.FILE_ORDER[tag] or 0) + altOrder
            -- Upstream has no equivalent line, because it stores a Composite
            -- tag's VALUE as a map of the tag keys it was built from and only
            -- resolves that map when the value is read -- after this copy that
            -- resolution happens against the MAIN file, so upstream's
            -- "File1:all" really does print the main file's ImageSize/Aperture/
            -- LightValue under the alternate file's keys. This port stores the
            -- finished ValueConv/PrintConv pair in BOTH instead, so the pair
            -- has to travel with the value: without it a copied Composite tag
            -- would re-run its PrintConv against the main file's tags, which
            -- for GPSPosition means reading a GPSLatitude that isn't there.
            -- The result is that a copied Composite tag keeps the alternate
            -- file's own value here.
            self.BOTH[vtag] = et.BOTH[tag]
        end
        tags[i] = vtag
    end
end

--------------------------------------------------------------------------------
-- Set list of found tags from previously requested tags
-- Inputs: 0) ExifTool object reference
-- Returns: 0) Reference to list of found tag keys (in order of requested tags)
--          1) Reference to list of indices for tags requested by value
--          2) Reference to list of indices for tags specified by wildcard or "all"
-- Notes: index lists are returned in increasing order
-- (Lua has no wantarray: all three are always returned; the indices are
--  0-based like upstream's.  The first match of a plain tag name is the
--  same every run (grepTagCase, perl.keys order); where upstream takes all
--  matching `keys %$tagHash`, the order does not matter, since several
--  matches are sorted by file order, and the list of all tags is sorted by
--  file order here too)
function ExifTool:SetFoundTags()
    local options = self.OPTIONS
    local reqTags = self.REQUESTED_TAGS or {}
    local duplicates = options.Duplicates
    local exclude = options.Exclude
    local fileOrder = self.FILE_ORDER
    local groupOptions = {}
    -- ignore empty group options
    local optNames = {}
    for opt in pairs(options) do
        if perl.matches(opt, '^Group') then optNames[#optNames + 1] = opt end
    end
    tsort(optNames)
    for _, opt in ipairs(optNames) do
        if perlTruthy(options[opt]) then groupOptions[#groupOptions + 1] = opt end
    end
    local doDups = perlTruthy(duplicates) or exclude ~= nil or #groupOptions > 0
    local tag, rtnTags
    local byValue, wildTags = {}, {}

    -- (`keys %$tagHash`, see above: by file order, ties by name.  The keys
    --  are dealt out by file order value and the few distinct values are
    --  sorted as plain numbers -- no Lua comparator call per comparison.  As
    --  in byOrder, the first key of a value is kept as it is, a list of the
    --  keys of a value (sorted by name) is made only on a tie)
    local function sortedKeys(tagHash, order)
        local first, more, orders, no = {}, nil, {}, 0
        for k in pairs(tagHash) do
            local o = order[k] or 999
            if first[o] == nil then
                first[o] = k
                no = no + 1
                orders[no] = o
            else
                more = more or {}
                local m = more[o]
                if m then m[#m + 1] = k else more[o] = { first[o], k } end
            end
        end
        tsort(orders)
        local keys, n = {}, 0
        for j = 1, no do
            local o = orders[j]
            local m = more and more[o]
            if m then
                tsort(m, perl.lt)
                for i = 1, #m do n = n + 1 keys[n] = m[i] end
            else
                n = n + 1
                keys[n] = first[o]
            end
        end
        return keys
    end

    -- only return requested tags if specified
    if #reqTags > 0 then
        rtnTags = {}
        -- scan through the requested tags and generate a list of tags we found
        local tagHash = self.VALUE
        for _, reqTag in ipairs(reqTags) do
            local matches, group, allGrp, allTag, byVal, g8 = {}, nil, false, false, false, nil
            local et = self
            local g, t = perl.matches(reqTag, '^(.*):(.+)')
            if g then
                group, tag = g, t
                if perl.matches(group, [[(?i)^(\*|all)$]]) then
                    allGrp = true
                else
                    local num = perl.matches(reqTag, [[(?i)\bfile(\d+):]])
                    if num then
                        g8 = 'File' .. num
                        et = self.ALT_EXIFTOOL[g8] or self
                        fileOrder = et.FILE_ORDER
                        tagHash = et.VALUE
                    elseif not perl.matches(group, [[^[-\w:]*$]]) then
                        self:Warn("Invalid group name '" .. group .. "'")
                        group = 'invalid'
                    end
                end
            else
                tag = reqTag
            end
            if perl.matches(tag, '#$') then
                tag = perl.subst(tag, '#$', '')
                if perlTruthy(options.PrintConv) then byVal = true end
            end
            if tagHash[reqTag] ~= nil and not doDups then
                matches[1] = tag
            elseif perl.matches(tag, [[(?i)^(\*|all)$]]) then
                -- tag name of '*' or 'all' matches all tags
                for k in pairs(tagHash) do
                    if doDups or allGrp then
                        if not k:find('#', 1, true) then matches[#matches + 1] = k end
                    elseif not k:find(' ', 1, true) then
                        matches[#matches + 1] = k
                    end
                end
                if #matches == 0 then goto nextReqTag end -- don't want entry in list for '*' tag
                allTag = true
            elseif perl.matches(tag, '[*?]') then
                -- allow wildcards in tag names
                tag = perl.tr(tag, '-_A-Za-z0-9*?', '', 'dc') -- sterilize
                tag = perl.subst(tag, [[\*]], '[-\\w]*', 'g')
                tag = perl.subst(tag, [[\?]], '[-\\w]', 'g')
                if doDups or allGrp then tag = tag .. '( \\(.*)?' end
                for k in pairs(tagHash) do
                    if perl.isMatchDyn(k, '(?i)^' .. tag .. '$') then matches[#matches + 1] = k end
                end
                if #matches == 0 then goto nextReqTag end -- don't want entry in list for wildcard tags
                allTag = true
            elseif doDups or group ~= nil then
                tag = perl.tr(tag, '-_A-Za-z0-9', '', 'dc') -- sterilize
                -- must also look for tags like "Tag (1)"
                -- (but be sure not to match temporary ValueConv entries like "Tag #")
                -- (port: util.tagKeyGrep of lexiftool.util runs these lines in
                --  C for keys that are all strings: WritePDF's ImageInfo asks
                --  for three tags with Duplicates, a few hundred keys each)
                -- for k in pairs(tagHash) do
                --     if perl.isMatchDyn(k, '(?i)^' .. tag .. [[( \(|$)]]) then matches[#matches + 1] = k end
                -- end
                if not tagKeyGrep(tagHash, tag, matches) then
                    for k in pairs(tagHash) do
                        if perl.isMatchDyn(k, '(?i)^' .. tag .. [[( \(|$)]]) then matches[#matches + 1] = k end
                    end
                end
            elseif perl.matches(tag, [[^[-\w]+$]]) then
                -- find first matching value
                -- (use in list context to return value instead of count)
                -- (port: the tag is [-\w]+, so the match is grepTagCase's
                --  case-insensitive equality, first in perl.keys order)
                matches[1] = grepTagCase(tagHash, tag)
            else
                self:Warn("Invalid tag name '" .. perl.str(tag) .. "'")
            end
            if group ~= nil and not allGrp then
                -- keep only specified group
                matches = et:GroupMatches(group, matches, true)
                if not (#matches > 0 or not allTag) then goto nextReqTag end
            end
            if #matches > 1 then
                -- maintain original file order for multiple tags
                tsort(matches, function(a, b)
                    local fa, fb = fileOrder[a] or 999, fileOrder[b] or 999
                    if fa ~= fb then return fa < fb end
                    return perl.lt(a, b)
                end)
                -- return only the highest priority tag unless duplicates wanted
                if not (doDups or allTag or allGrp) then
                    tag = table.remove(matches, 1)
                    local oldPriority = et.PRIORITY[tag] or 1
                    if oldPriority == 0 then oldPriority = 1 end
                    for _, m in ipairs(matches) do
                        local priority = et.PRIORITY[m]
                        if priority == nil then priority = 1 end
                        if priority >= oldPriority then
                            tag = m
                            oldPriority = priority
                            if oldPriority == 0 then oldPriority = 1 end
                        end
                    end
                    matches = { tag }
                end
            elseif #matches == 0 then
                -- put entry in return list even without value (value is undef)
                matches[1] = byVal and (perl.str(tag) .. ' #(0)') or (perl.str(tag) .. ' (0)')
                -- bogus file order entry to avoid warning if sorting in file order
                self.FILE_ORDER[matches[1]] = 999999999
            end
            -- copy over necessary information for tags from alternate files
            if g8 then
                self:CopyAltInfo(g8, matches)
                -- restore variables to original values for main file
                fileOrder = self.FILE_ORDER
                tagHash = self.VALUE
            end
            -- save indices of tags extracted by value
            if byVal then
                for i = #rtnTags, #rtnTags + #matches - 1 do byValue[#byValue + 1] = i end
            end
            -- save indices of wildcard tags
            if allTag then
                for i = #rtnTags, #rtnTags + #matches - 1 do wildTags[#wildTags + 1] = i end
            end
            for _, m in ipairs(matches) do rtnTags[#rtnTags + 1] = m end
            ::nextReqTag::
        end
    else
        -- no requested tags, so we want all tags
        local allTags = {}
        if doDups then
            allTags = sortedKeys(self.VALUE, fileOrder)
        else
            -- only include tag if it doesn't end in a copy number
            for _, k in ipairs(sortedKeys(self.VALUE, fileOrder)) do
                if not k:find(' ', 1, true) then allTags[#allTags + 1] = k end
            end
        end
        rtnTags = allTags
    end

    -- filter excluded tags and group options
    -- (the port also publishes the excluded keys as EXCLUDED_TAGS, for the
    --  CLI's own duplicate handling -- see main.lua)
    -- (upstream's `while (...) { ... last; }` is a block to break out of;
    --  here an `if` with a goto to its end)
    self.EXCLUDED_TAGS = nil
    if (exclude ~= nil or #groupOptions > 0) and #rtnTags > 0 then
        if exclude ~= nil then
            local excludeHash = {}
            for _, pat in ipairs(exclude) do
                local group
                local g, t = perl.matches(pat, '^(.*):(.+)')
                if g then
                    group, tag = g, t
                    if perl.matches(group, [[(?i)^(\*|all)$]]) then
                        group = nil
                    elseif not perl.matches(group, [[^[-\w:]*$]]) then
                        self:Warn("Invalid group name '" .. group .. "'")
                        group = 'invalid'
                    end
                else
                    tag = pat
                end
                local matches = {}
                if perl.matches(tag, [[(?i)^(\*|all)$]]) then
                    for k, m in ipairs(rtnTags) do matches[k] = m end
                else
                    -- allow wildcards in tag names
                    tag = perl.subst(tag, [[\*]], '[-\\w]*', 'g')
                    tag = perl.subst(tag, [[\?]], '[-\\w]', 'g')
                    for _, m in ipairs(rtnTags) do
                        if perl.isMatchDyn(m, '(?i)^' .. tag .. '( |$)') then matches[#matches + 1] = m end
                    end
                end
                if perlTruthy(group) and #matches > 0 then
                    matches = self:GroupMatches(group, matches, true)
                end
                for _, m in ipairs(matches) do excludeHash[m] = 1 end
            end
            self.EXCLUDED_TAGS = excludeHash
            if next(excludeHash) then
                -- remove excluded tags from return list(s)
                rtnTags = ExifTool.RemoveTagsFromList(rtnTags, byValue, wildTags, excludeHash)
                if #rtnTags == 0 then goto doneFilter end -- all done if nothing left
            end
            if perlTruthy(duplicates) and #groupOptions == 0 then goto doneFilter end
        end
        -- filter groups if requested, or to remove duplicates
        local keepTags, wantGroup = {}, {}
        local allGroups = 1
        -- build hash of requested/excluded group names for each group family
        local wantOrder = 0
        local families = {}   -- (upstream's `keys %wantGroup`, in the order first seen)
        for _, groupOpt in ipairs(groupOptions) do
            local family = perl.matches(groupOpt, [[^Group(\d*(:\d+)*)]])
            if family then
                if family == '' then family = '0' end
                if not wantGroup[family] then
                    wantGroup[family] = {}
                    families[#families + 1] = family
                end
                local groupList = options[groupOpt]
                if type(groupList) ~= 'table' then groupList = { groupList } end
                for _, g in ipairs(groupList) do
                    -- groups have priority in order they were specified
                    wantOrder = wantOrder + 1
                    local groupName, want
                    local neg = perl.matches(g, '^-(.*)')
                    if neg then
                        -- excluded group begins with '-'
                        groupName = neg
                        want = 0            -- we don't want tags in this group
                    else
                        groupName = g
                        want = wantOrder    -- we want tags in this group
                        allGroups = 0       -- don't want all groups if we requested one
                    end
                    wantGroup[family][groupName] = want
                end
            end
        end
        -- loop through all tags and decide which ones we want
        local bestTag = {}
        for _, t in ipairs(rtnTags) do
            tag = t
            local wantTag = allGroups   -- want tag by default if want all groups
            for _, family in ipairs(families) do
                local fam = tonumber(family) or family
                local group = self:GetGroup(tag, fam)
                local wanted = wantGroup[family][group]
                if wanted ~= nil then
                    if wanted == 0 then goto nextGrTag end  -- skip tag if group excluded
                    -- take lowest non-zero want flag
                    if not (wantTag ~= 0 and wantTag < wanted) then wantTag = wanted end
                end
            end
            if wantTag == 0 then goto nextGrTag end
            if perlTruthy(duplicates) then
                keepTags[tag] = 1
                goto nextGrTag
            end
            do
                -- determine which tag we want to keep
                local tagName = ExifTool.GetTagName(tag)
                local best = bestTag[tagName]
                if best ~= nil then
                    if wantTag > keepTags[best] then goto nextGrTag end
                    if wantTag == keepTags[best] then
                        -- want two tags with the same name -- keep the latest one
                        local tagNum = perl.matches(tag, [[ \((\d+)\)$]])
                        if tagNum then
                            local bestNum = perl.matches(best, [[ \((\d+)\)$]])
                            if not bestNum or perl.num(bestNum, '>') > perl.num(tagNum, '>') then goto nextGrTag end
                        end
                    end
                    -- this tag is better, so delete old best tag
                    keepTags[best] = nil
                end
                keepTags[tag] = wantTag     -- keep this tag (for now...)
                bestTag[tagName] = tag      -- this is our current best tag
            end
            ::nextGrTag::
        end
        -- include only tags we want to keep in return lists
        rtnTags = ExifTool.RemoveTagsFromList(rtnTags, byValue, wildTags, keepTags, 1)
    end
    ::doneFilter::
    self.FOUND_TAGS = rtnTags     -- save found tags

    -- return reference to found tag keys (and list of indices of tags to extract by value)
    return rtnTags, byValue, wildTags
end

--------------------------------------------------------------------------------
-- Utility to load our write routines if required (called via AUTOLOAD)
-- Inputs: 0) autoload function, 1-N) function arguments
-- Returns: result of function or dies if function not available
-- (port: Lua has no AUTOLOAD -- the stand-ins for the Write*.pl subs call this
--  with the Perl name of the sub; `require $file` loads the matching Lua
--  module (Image/ExifTool/WriteExif.pl -> lexiftool.WriteExif, Writer.pl ->
--  lexiftool.Writer) and `&$autoload` is that module's function of the name)
-- (port: Perl defines the sub on the first call, and later calls of it no
--  longer reach AUTOLOAD; the stand-ins here keep their identity and call
--  DoAutoLoad every time, so the sub found is kept per name)
local autoloaded = { }
function ExifTool.DoAutoLoad(autoload, ...)
    local loaded = autoloaded[autoload]
    if loaded then return loaded(...) end
    local callInfo = perl.split('::', autoload)
    local file = 'Image/ExifTool/Write'

    if callInfo[#callInfo] == 'DESTROY' then return end
    if #callInfo == 4 then
        -- load Image/ExifTool/WriteMODULE.pl
        file = file .. callInfo[3] .. '.pl'
    elseif callInfo[#callInfo] == 'ShiftTime' then
        file = 'Image/ExifTool/Shift.pl'  -- load Shift.pl
    else
        -- load Image/ExifTool/Writer.pl
        file = file .. 'r.pl'
    end
    -- attempt to load the package
    local ok, module = pcall(require, 'lexiftool.' .. file:match('^Image/ExifTool/(.*)%.pl$'))
    if not ok then perl.die("Error while attempting to call " .. autoload .. "\n" .. tostring(module) .. "\n") end
    local func = module[callInfo[#callInfo]]
    if func == nil then
        -- reproduce Perl's standard 'undefined subroutine' message:
        perl.die("Undefined subroutine " .. autoload .. " called\n")
    end
    autoloaded[autoload] = func
    return func(...)     -- call the function
end

--------------------------------------------------------------------------------
-- Add cleanup routine to call before returning from Extract
-- Inputs: 0) ExifTool ref, 1) code ref to routine with ExifTool ref as an argument
function ExifTool:AddCleanup(sub)
    if not self.Cleanup then self.Cleanup = { } end
    self.Cleanup[#self.Cleanup + 1] = sub
end

--------------------------------------------------------------------------------
-- Add warning tag
-- Inputs: 0) ExifTool object reference, 1) warning message
--         2) 0=normal warning, 1=minor, 2=minor with behavioural change when
--            ignored, 3=warning shouldn't be issued with Validate option,
--            bit 0x04 set causes warning count to not be incremented
-- Returns: true if warning tag was added
-- (port: a Lua `true` for $ignorable is Perl's 1)
function ExifTool:Warn(str, ignorable)
    str = perl.str(str)
    local noWarn = self.OPTIONS.NoWarning
    local noCount
    if ignorable == true then ignorable = 1 end
    -- (eval { $str =~ /$noWarn/ }: a pattern that does not compile matches nothing)
    local function noWarnMatches()
        local ok, m = pcall(perl.isMatchDyn, str, noWarn)
        return ok and m
    end
    while perlTruthy(ignorable) do -- luacheck: ignore 512
        ignorable = perl.num(ignorable)
        if ignorable & 0x04 ~= 0 then
            noCount = 1
            ignorable = ignorable & 0x03
            if ignorable == 0 then break end
        end
        local ign = ignorable & 0x03
        if perlTruthy(self.OPTIONS.IgnoreMinorErrors) then return 0 end
        if ign == 3 and perlTruthy(self.OPTIONS.Validate) then return 0 end
        if noWarn ~= nil and noWarnMatches() then return 1 end
        str = (ign == 2 and '[Minor] ' or '[minor] ') .. str
        break
    end
    if not (noWarn ~= nil and noWarnMatches()) then
        -- add each warning only once but count number of occurrences
        if self.WAS_WARNED[str] then
            if not noCount then self.WAS_WARNED[str] = self.WAS_WARNED[str] + 1 end
        else
            self:FoundTag('Warning', str)
            self.WAS_WARNED[str] = 1
        end
    end
    return 1
end

--------------------------------------------------------------------------------
-- Add error tag
-- Inputs: 0) ExifTool object reference, 1) error message, 2) true if minor
-- Returns: true if error tag was added, otherwise warning was added
function ExifTool:Error(msg, ignorable)
    msg = perl.str(msg)
    if self.DemoteErrors and not perlTruthy(self.OPTIONS.StrictWrite) then
        self:Warn('[error] ' .. msg)
        self.DemoteErrors = self.DemoteErrors + 1
        self.ErrorWasDemoted = 1
        return 1
    elseif ignorable and perlTruthy(ignorable) then
        if perlTruthy(self.OPTIONS.IgnoreMinorErrors) then
            self:Warn(msg)
            return 0
        end
        msg = '[minor] ' .. msg
    end
    self:FoundTag('Error', msg)
    return 1
end

--------------------------------------------------------------------------------
-- Expand shortcuts
-- Inputs: 0) reference to list of tags, 1) set to remove trailing '#'
-- Notes: Handles leading '-' for excluded tags, trailing '#' for ValueConv,
--        multiple group names, and redirected tags
-- (upstream ExifTool.pm:5668; the list is rewritten in place as upstream's
--  `@$tagList = @expandedTags`, and also returned for convenience)
function ExifTool.ExpandShortcuts(tagList, removeSuffix)
    if not (tagList and #tagList > 0) then return tagList end

    local Shortcuts = require('lexiftool.Shortcuts')

    -- (upstream: `grep /^\Q$tag\E$/i, keys %Image::ExifTool::Shortcuts::Main`)
    local function findShortcut(name)
        local lcName = lc(name)
        for k in pairs(Shortcuts.Main) do
            if lc(k) == lcName then return k end
        end
        return nil
    end

    -- expand shortcuts
    local suffix = removeSuffix and '' or '#'
    local expandedTags = {}
    for _, entry in ipairs(tagList) do
        -- skip things like options hash references in list
        if type(entry) ~= 'string' then
            expandedTags[#expandedTags + 1] = entry
            goto nextEntry
        end
        do
            -- remove leading '-'
            local excl, tag = perl.matches(entry, '(?s)^(-?)(.*)')
            local post, pre, v
            local post2 = {}
            -- handle redirection
            local t1, p1
            if excl == '' then t1, p1 = perl.matches(tag, '(?s)(.+?)([-+]?[<>].+)') end
            if t1 then
                tag, post = t1, p1
                if perl.matches(post, '^[-+]?>') or not perl.matches(post, [[\$]]) then
                    -- expand shortcuts in postfix (rhs of redirection)
                    local op, p2, t2 = perl.matches(post, '([-+]?[<>])(.+:)?(.+)')
                    if not p2 then p2 = '' end
                    if perl.matches(t2, '#$') then  -- ValueConv suffix
                        t2 = perl.subst(t2, '#$', '')
                        v = suffix
                    else
                        v = ''
                    end
                    local match = findShortcut(t2)
                    if match then
                        for _, st in ipairs(Shortcuts.Main[match]) do
                            if not perl.matches(st, '^-') then  -- ignore excluded tags
                                if p2 ~= '' and perl.matches(st, '(.+:)(.+)') then
                                    post2[#post2 + 1] = op .. st .. v
                                else
                                    post2[#post2 + 1] = op .. p2 .. st .. v
                                end
                            end
                        end
                        if #post2 == 0 then goto nextEntry end
                        post = table.remove(post2, 1)
                    end
                end
            else
                post = ''
            end
            -- handle group names
            local g, t = perl.matches(tag, '(?s)(.+:)(.+)')
            if g then
                pre, tag = g, t
            else
                pre = ''
            end
            if perl.matches(tag, '#$') then  -- ValueConv suffix
                tag = perl.subst(tag, '#$', '')
                v = suffix
            else
                v = ''
            end
            -- loop over all postfixes
            while true do
                -- expand the tag name
                local match = findShortcut(tag)
                if match then
                    if excl ~= '' then
                        -- entry starts with '-', so exclude all tags in this shortcut
                        for _, st in ipairs(Shortcuts.Main[match]) do
                            if not perl.matches(st, '^-') then  -- ignore excluded exclude tags
                                -- group of expanded tag takes precedence
                                if pre ~= '' and perl.matches(st, '(.+:)(.+)') then
                                    expandedTags[#expandedTags + 1] = excl .. st
                                else
                                    expandedTags[#expandedTags + 1] = excl .. pre .. st
                                end
                            end
                        end
                    elseif #pre > 0 or #post > 0 or v ~= '' then
                        for _, st in ipairs(Shortcuts.Main[match]) do
                            local m1, m2, m3 = perl.matches(st, '(-?)(.+:)?(.+)')
                            if m2 then
                                -- group from expanded tag takes precedence
                                expandedTags[#expandedTags + 1] = st .. v .. post
                            else
                                expandedTags[#expandedTags + 1] = m1 .. pre .. m3 .. v .. post
                            end
                        end
                    else
                        for _, st in ipairs(Shortcuts.Main[match]) do
                            expandedTags[#expandedTags + 1] = st
                        end
                    end
                else
                    expandedTags[#expandedTags + 1] = excl .. pre .. tag .. v .. post
                end
                if #post2 == 0 then break end
                post = table.remove(post2, 1)
            end
        end
        ::nextEntry::
    end
    for k = #tagList, 1, -1 do tagList[k] = nil end
    for k, t in ipairs(expandedTags) do tagList[k] = t end
    return tagList
end

-- set new values from information in specified file
-- (upstream AUTOLOADs it from Writer.pl; the body is in Writer.lua)
function ExifTool:SetNewValuesFromFile(srcFile, ...)
    return ExifTool.DoAutoLoad('Image::ExifTool::SetNewValuesFromFile', self, srcFile, ...)
end

--------------------------------------------------------------------------------
-- WriteJPEG : Write JPEG image
-- (upstream AUTOLOADs it from Writer.pl; the body is in Writer.lua)
function ExifTool:WriteJPEG(dirInfo)
    return ExifTool.DoAutoLoad('Image::ExifTool::WriteJPEG', self, dirInfo)
end

--------------------------------------------------------------------------------
-- Write information back to file
-- (upstream AUTOLOADs it from Writer.pl; the body is in Writer.lua)
function ExifTool:WriteInfo(infile, outfile, outType)
    return ExifTool.DoAutoLoad('Image::ExifTool::WriteInfo', self, infile, outfile, outType)
end

--------------------------------------------------------------------------------
-- Copy file attributes from one file to another
-- (upstream AUTOLOADs it from Writer.pl; the body is in Writer.lua)
function ExifTool:CopyFileAttrs(src, dst)
    return ExifTool.DoAutoLoad('Image::ExifTool::CopyFileAttrs', self, src, dst)
end

--------------------------------------------------------------------------------
-- Convert a floating point number (or 'inf' or 'undef' or a fraction) into a rational
-- (upstream AUTOLOADs it from Writer.pl; the body is in Writer.lua)
function ExifTool.Rationalize(val, maxInt)
    return ExifTool.DoAutoLoad('Image::ExifTool::Rationalize', val, maxInt)
end

--------------------------------------------------------------------------------
-- write to file or memory
-- (upstream AUTOLOADs it from Writer.pl; the body is in Writer.lua)
function ExifTool.Write(outfile, ...)
    return ExifTool.DoAutoLoad('Image::ExifTool::Write', outfile, ...)
end

--------------------------------------------------------------------------------
-- get current position in output file (or end of file if a scalar reference)
-- (upstream AUTOLOADs it from Writer.pl; the body is in Writer.lua)
function ExifTool.Tell(outfile)
    return ExifTool.DoAutoLoad('Image::ExifTool::Tell', outfile)
end

--------------------------------------------------------------------------------
-- write binary data value (with current byte ordering)
-- (upstream AUTOLOADs it from Writer.pl; the body is in Writer.lua)
function ExifTool.WriteValue(val, format, count, dataPt, offset)
    return ExifTool.DoAutoLoad('Image::ExifTool::WriteValue', val, format, count, dataPt, offset)
end

--------------------------------------------------------------------------------
-- Write to binary data block
-- (upstream AUTOLOADs it from Writer.pl; the body is in Writer.lua)
function ExifTool:WriteBinaryData(dirInfo, tagTablePtr)
    return ExifTool.DoAutoLoad('Image::ExifTool::WriteBinaryData', self, dirInfo, tagTablePtr)
end

--------------------------------------------------------------------------------
-- check new value for binary data block
-- (upstream AUTOLOADs it from Writer.pl; the body is in Writer.lua)
function ExifTool:CheckBinaryData(tagInfo, valPtr)
    return ExifTool.DoAutoLoad('Image::ExifTool::CheckBinaryData', self, tagInfo, valPtr)
end

--------------------------------------------------------------------------------
-- Write TIFF as a directory
-- (upstream AUTOLOADs it from Writer.pl; the body is in Writer.lua)
function ExifTool:WriteTIFF(dirInfo, tagTablePtr)
    return ExifTool.DoAutoLoad('Image::ExifTool::WriteTIFF', self, dirInfo, tagTablePtr)
end

--------------------------------------------------------------------------------
-- Add trailers as a block
-- (upstream AUTOLOADs it from Writer.pl; the body is in Writer.lua)
function ExifTool:AddNewTrailers(...)
    return ExifTool.DoAutoLoad('Image::ExifTool::AddNewTrailers', self, ...)
end

--------------------------------------------------------------------------------
-- Rename a file (with patch for Windows Unicode file names, and other problem)
-- (upstream AUTOLOADs it from Writer.pl; the body is in Writer.lua)
function ExifTool:Rename(old, new)
    return ExifTool.DoAutoLoad('Image::ExifTool::Rename', self, old, new)
end

--------------------------------------------------------------------------------
-- Delete a file (with patch for Windows Unicode file names)
-- (upstream AUTOLOADs it from Writer.pl; the body is in Writer.lua)
function ExifTool:Unlink(...)
    return ExifTool.DoAutoLoad('Image::ExifTool::Unlink', self, ...)
end

--------------------------------------------------------------------------------
-- Add hash of Composite tags to our composites
-- Inputs: 0) hash reference to table of Composite tags to add or module name,
--         1) override existing tag definition
-- (port: a module adds its Composite tags while it is still being loaded,
--  i.e. before `require` has entered it in package.loaded, so with a module
--  name the caller passes its module table as 2) -- the stand-in for Perl's
--  symbolic reference to the package hash `%{"${add}::Composite"}`)
function ExifTool.AddCompositeTags(add, override, pkg)
    local module, prefix, tagID
    if type(add) ~= 'table' then
        prefix = add:gsub('.*%.', '')
        module = add
        add = (pkg or package.loaded[module]).Composite
        prefix = prefix .. '-'
    else
        prefix = 'UserDefined-'
    end
    local defaultGroups = add.GROUPS
    local compTable = ExifTool.GetTagTable('lexiftool.ExifTool.Composite')

    -- make sure default groups are defined in families 0 and 1
    if defaultGroups then
        if not defaultGroups[0] then defaultGroups[0] = 'Composite' end
        if not defaultGroups[1] then defaultGroups[1] = 'Composite' end
        if not defaultGroups[2] then defaultGroups[2] = 'Other' end
    else
        defaultGroups = { [0] = 'Composite', [1] = 'Composite', [2] = 'Other' }
        add.GROUPS = defaultGroups
    end
    ExifTool.SetupTagTable(add)    -- generate Name, TagID, etc
    for _, id in ipairs(perl.sort(ExifTool.TagTableKeys(add))) do
        tagID = id
        if ExifTool.specialTags[tagID] then goto nextTag end   -- must skip special tags
        do
            local tagInfo = add[tagID]
            local new = prefix .. tagID     -- new tag ID for Composite table
            if perlTruthy(tagInfo.Writable) then tagInfo.Module = module end
            if override and tagInfo.Override == nil then tagInfo.Override = 1 end
            tagInfo.IsComposite = 1
            -- handle Composite tags with the same name
            if compositeID[tagID] then
                -- determine if we want to override this tag
                -- (=0 keep both, >0 override, <0 keep existing)
                local over = (tagInfo.Override or 0) - (compTable[compositeID[tagID][1]].Override or 0)
                if over < 0 then goto nextTag end
                if over ~= 0 then
                    -- remove existing tags with this ID
                    for _, oldID in ipairs(compositeID[tagID]) do compTable[oldID] = nil end
                    compositeID[tagID] = nil
                end
            end
            -- make sure new TagID is unique by adding index if necessary
            -- (could only happen for UserDefined tags now that module name is added to tag ID)
            local n = 0
            while compTable[new] do
                if n ~= 0 then new = new:gsub('%-%d+$', '') end
                n = n + 1
                new = new .. '-' .. n
            end
            -- use new ID and save it so we can use it in TagLookup
            if tagID ~= new then tagInfo.NewTagID = new end

            -- add new ID to lookup of Composite tag ID's
            if not compositeID[tagID] then compositeID[tagID] = { } end
            table.insert(compositeID[tagID], 1, new)  -- (most recent one first)

            -- convert scalar Require/Desire/Inhibit entries
            local hashes, scalars, used = { }, { }, { }
            for _, type_ in ipairs({ 'Require', 'Desire', 'Inhibit' }) do
                local req = tagInfo[type_]
                if req then
                    local into = type(req) == 'table' and hashes or scalars
                    into[#into + 1] = type_
                end
            end
            if #scalars > 0 then
                -- make lookup for indices that are used
                for _, type_ in ipairs(hashes) do
                    for idx in pairs(tagInfo[type_]) do used[idx] = 1 end
                end
                local next_ = 0
                for _, type_ in ipairs(scalars) do
                    while used[next_] do next_ = next_ + 1 end
                    tagInfo[type_] = { [next_] = tagInfo[type_] }
                    next_ = next_ + 1
                end
            end
            -- add this Composite tag to our main Composite table
            tagInfo.Table = compTable
            -- (use the original TagID, even if we changed it, so don't do this:)
            tagInfo.TagID = new
            -- save tag under new ID in Composite table
            compTable[new] = tagInfo
            -- set all default groups in tag
            local groups = tagInfo.Groups
            if not groups then groups = { }; tagInfo.Groups = groups end
            -- fill in default groups
            for k, v in pairs(defaultGroups) do
                if not groups[k] then groups[k] = v end
            end
            -- set flag indicating group list was built
            tagInfo.GotGroups = 1
        end
        ::nextTag::
    end
end

--------------------------------------------------------------------------------
-- Add tags to TagLookup (used for writing)
-- Inputs: 0) source hash of tag definitions, 1) name of destination tag table
function ExifTool.AddTagsToLookup(tagHash, table_)
    local TagLookup = package.loaded['lexiftool.TagLookup']
    if TagLookup and TagLookup.AddTags then
        TagLookup.AddTags(tagHash, table_)
    elseif not ExifTool.pluginTagsAdded[tagHash] then
        -- queue these tags until TagLookup is loaded
        ExifTool.pluginTags = ExifTool.pluginTags or { }
        table.insert(ExifTool.pluginTags, { tagHash, table_ })
        -- set flag so we don't load same tags twice
        ExifTool.pluginTagsAdded[tagHash] = 1
    end
end
ExifTool.pluginTagsAdded = { }  -- (upstream %Image::ExifTool::pluginTags, the hash of the same name)

--------------------------------------------------------------------------------
-- Expand tagInfo Flags
-- Inputs: 0) tagInfo hash ref
-- Notes: $$tagInfo{Flags} must be defined to call this routine
function ExifTool.ExpandFlags(tagInfo)
    local flags = tagInfo.Flags
    if perl.ref(flags) == 'ARRAY' then
        for _, flag in ipairs(flags) do  -- (foreach (@$flags): flag is $_)
            tagInfo[flag] = 1
        end
    elseif perl.ref(flags) == 'HASH' then
        for key, val in pairs(flags) do  -- (foreach $key (keys %$flags))
            tagInfo[key] = val
        end
    else
        tagInfo[flags] = 1
    end
end

--------------------------------------------------------------------------------
-- Set up tag table (must be done once for each tag table used)
-- Inputs: 0) Reference to tag table
-- Notes: - generates 'Name' field from key if it doesn't exist
--        - stores 'Table' pointer and 'TagID' value
--        - expands 'Flags' for quick lookup
-- (port: the keys of TagTableKeys are visited with pairs -- each tagInfo
--  belongs to one table entry, so the order cannot matter, and sorting the
--  keys of every table as it loads is measurable; and a plain tagInfo hash
--  is set up through one reused one-element list, setupOne, not through
--  GetTagInfoList, which keeps a list per hash for the lookups that follow
--  -- most tags of a loaded table are never looked up)
local setupOne = { }
function ExifTool.SetupTagTable(tagTablePtr)
    local avoid = tagTablePtr.AVOID
    for tagID, entry in pairs(tagTablePtr) do
        if specialTags[tagID] then goto next end
        local infoArray
        if type(entry) == 'table' and entry[1] == nil then    -- (port: see above)
            setupOne[1] = entry
            infoArray = setupOne
        else
            infoArray = ExifTool.GetTagInfoList(tagTablePtr, tagID)
        end
        -- process conditional tagInfo arrays
        for _, tagInfo in ipairs(infoArray) do
            tagInfo.Table = tagTablePtr
            tagInfo.TagID = tagID
            if not --[[truthy]](tagInfo.Name ~= nil and tagInfo.Name ~= '' and tagInfo.Name ~= '0') then tagInfo.Name = ExifTool.MakeTagName(tagID) end
            if tagInfo.Flags then ExifTool.ExpandFlags(tagInfo) end
            if avoid ~= nil then tagInfo.Avoid = avoid end
            -- calculate BitShift from Mask if necessary
            if --[[truthy]](tagInfo.Mask ~= nil and tagInfo.Mask ~= 0) and tagInfo.BitShift == nil then
                local mask, bitShift = tagInfo.Mask, 0
                while mask & (1 << bitShift) == 0 do bitShift = bitShift + 1 end
                tagInfo.BitShift = bitShift
            end
        end
        if #infoArray > 1 then
            -- add an "Index" member to each tagInfo in a list
            local index = 0
            for _, tagInfo in ipairs(infoArray) do
                tagInfo.Index = index
                index = index + 1
            end
        end
        ::next::
    end
end

--------------------------------------------------------------------------------
-- Is this a PC system?
-- Returns: true for PC systems
-- uses lookup for O/S names which may use a backslash as a directory separator
-- (ref File::Spec of PathTools-3.2701)
isPC = { MSWin32 = 1, os2 = 1, dos = 1, NetWare = 1, symbian = 1, cygwin = 1 }
function ExifTool.IsPC()
    return isPC[perl.osname()]
end

--------------------------------------------------------------------------------
-- Utilities to check for numerical types
-- Inputs: 0) value;  Returns: true if value is a numerical type
-- Notes: May change commas to decimals in floats for use in other locales
-- (port: true/false, since a Perl 0 would be true in Lua; Lua cannot change
--  the caller's argument, so the comma form is only accepted, not
--  translated)
function ExifTool.IsFloat(val)
    if perl.isMatch(val, [[^[+-]?(?=\d|\.\d)\d*(\.\d*)?([Ee]([+-]?\d+))?$]]) then return true end
    -- allow comma separators (for other locales)
    if not perl.isMatch(val, [[^[+-]?(?=\d|,\d)\d*(,\d*)?([Ee]([+-]?\d+))?$]]) then return false end
    -- (but translate ',' to '.': not here, see above)
    return true
end

function ExifTool.IsInt(val)
    return perl.str(val):match('^[+-]?%d+$') ~= nil
end

function ExifTool.IsHex(val)
    local s = perl.str(val):gsub('^0x', '')
    return #s >= 1 and #s <= 8 and s:match('^[0-9a-fA-F]+$') ~= nil
end

function ExifTool.IsRational(val)
    return perl.str(val):match('^[-+]?%d+/%d+$') ~= nil
end

-- round floating point value to specified number of significant digits
-- Inputs: 0) value, 1) number of sig digits;  Returns: rounded number
function ExifTool.RoundFloat(val, sig)
    return sprintf('%.' .. perl.str(sig) .. 'g', val)
end

-- Convert strings to floating point numbers (or undef)
-- Inputs: 0-N) list of strings (may be undef)
-- Returns: last value converted
-- (port: one value in, the converted value out -- Lua cannot change the
--  caller's arguments the way upstream's `foreach (@_)` does)
function ExifTool.ToFloat(v)
    if v == nil then return nil end
    -- (add 0 to convert "0.0" to "0" for tests)
    local m = perl.matches(v, [[((?:[+-]?)(?=\d|\.\d)\d*(?:\.\d*)?(?:[Ee](?:[+-]?\d+))?)]])
    if m ~= nil then return m + 0 end
    return nil
end

--------------------------------------------------------------------------------
-- Utility routines to for reading binary data values from file

unpackMotorola = { S = 'n', L = 'N', C = 'C', c = 'c' }
unpackIntel    = { S = 'v', L = 'V', C = 'C', c = 'c' }
unpackRev = { N = 'V', V = 'N', C = 'C', n = 'v', v = 'n', c = 'c' }

-- the following 4 variables are defined in 'use vars' instead of using 'my'
-- because mod_perl 5.6.1 apparently has a problem with setting file-scope 'my'
-- variables from within subroutines (ref communication with Pavel Merdin):
-- $swapBytes - set if EXIF header is not native byte ordering
-- $swapWords - swap 32-bit words in doubles (ARM quirk)
currentByteOrder = 'MM' -- current byte ordering ('II' or 'MM')
local unpackStd = unpackMotorola
-- (port: the byte order of the Get16u & Co. fast path in C, by SetByteOrder:
--  [1] big-endian for the unsigned codes (%unpackStd), [2] for the signed
--  ones (the order DoUnpack's swap gives); see Get8s)
local fastOrder = { true, true }

-- Swap bytes in data if necessary
-- Inputs: 0) data, 1) number of bytes
-- Returns: swapped data
function ExifTool.SwapBytes(val, bytes)
    if not swapBytes then return val end
    local newVal = ''
    -- (`$newVal .= substr($val, $bytes, 1) while $bytes--`)
    while bytes > 0 do bytes = bytes - 1 newVal = newVal .. substr(val, bytes, 1) end
    return newVal
end
-- Swap words.  Inputs: 8 bytes of data, Returns: swapped data
function ExifTool.SwapWords(val)
    if not (swapWords and perl.length(val) == 8) then return val end
    return substr(val,4,4) .. substr(val,0,4)
end

-- Unpack value, letting unpack() handle byte swapping
-- Inputs: 0) unpack template, 1) data reference, 2) offset
-- Returns: unpacked number
-- - uses value of %unpackStd to determine the unpack template
-- - can only be called for 'S' or 'L' templates since these are the only
--   templates for which you can specify the byte ordering.
-- (port: `x$_[2]` is the facade's offset argument, which returns the end
--  position after the values -- alone when the data is too short, so a
--  missing second result means no value)
function ExifTool.DoUnpackStd(t, dataPt, pos)
    if perlTruthy(pos) then
        local val, endPos = unpack_(unpackStd[t], dataPt, pos)
        if endPos == nil then return nil end
        return val
    end
    return (unpack_(unpackStd[t], dataPt))
end
-- same, but with reversed byte order
function ExifTool.DoUnpackRev(t, dataPt, pos)
    local fmt = unpackRev[unpackStd[t]]
    if perlTruthy(pos) then
        local val, endPos = unpack_(fmt, dataPt, pos)
        if endPos == nil then return nil end
        return val
    end
    return (unpack_(fmt, dataPt))
end
-- Pack value
-- Inputs: 0) template, 1) value, 2) data ref (or undef), 3) offset (if data ref)
-- Returns: packed value
function ExifTool.DoPackStd(t, v, dataPt, pos)
    local val = pack(unpackStd[t], v)
    if dataPt then substr(dataPt, pos, perl.length(val), val) end
    return val
end
-- same, but with reversed byte order
function ExifTool.DoPackRev(t, v, dataPt, pos)
    local val = pack(unpackRev[unpackStd[t]], v)
    if dataPt then substr(dataPt, pos, perl.length(val), val) end
    return val
end

-- Unpack value, handling the byte swapping manually
-- Inputs: 0) # bytes, 1) unpack template, 2) data reference, 3) offset
-- Returns: unpacked number
-- - uses value of $swapBytes to determine byte ordering
function ExifTool.DoUnpack(bytes, template, dataPt, pos)
    local val
    if swapBytes then
        val = ''
        -- (`$val .= substr($$dataPt,$pos+$bytes,1) while $bytes--`)
        while bytes > 0 do bytes = bytes - 1 val = val .. substr(dataPt,pos+bytes,1) end
    else
        val = substr(dataPt,pos,bytes)
    end
    if val == nil then return nil end
    return (unpack_(template,val))
end

-- Unpack double value
-- Inputs: 0) unpack template, 1) data reference, 2) offset
-- Returns: unpacked number
function ExifTool.DoUnpackDbl(template, dataPt, pos)
    local val = substr(dataPt,pos,8)
    if val == nil then return nil end
    -- swap bytes and 32-bit words (ARM quirk) if necessary, then unpack value
    return (unpack_(template, ExifTool.SwapWords(ExifTool.SwapBytes(val, 8))))
end

-- Inputs: 0) data reference, 1) offset into data
-- (port: Get8s .. Get32u are C closures over the upstream lines --
--  util.getIntFn of lexiftool.util, src/lexiftool/util.c: a Lua string or a
--  carray of bytes with an integer offset and the value inside the data is
--  read in C in the current byte order (fastOrder), the same value as the
--  upstream chain DoUnpackStd/DoUnpack -> perl.unpack without its Lua calls
--  per value; every other call -- a missing or non-integer offset, a
--  negative one, a value past the end, any other data -- runs the upstream
--  line, the Lua function below)
function ExifTool.Get8s(dataPt, pos)  return ExifTool.DoUnpackStd('c', dataPt, pos) end
function ExifTool.Get8u(dataPt, pos)  return ExifTool.DoUnpackStd('C', dataPt, pos) end
function ExifTool.Get16s(dataPt, pos) return ExifTool.DoUnpack(2, 's', dataPt, pos) end
function ExifTool.Get16u(dataPt, pos) return ExifTool.DoUnpackStd('S', dataPt, pos) end
function ExifTool.Get32s(dataPt, pos) return ExifTool.DoUnpack(4, 'l', dataPt, pos) end
function ExifTool.Get32u(dataPt, pos) return ExifTool.DoUnpackStd('L', dataPt, pos) end
ExifTool.Get8s = util.getIntFn(ExifTool.Get8s, fastOrder, 1, true)
ExifTool.Get8u = util.getIntFn(ExifTool.Get8u, fastOrder, 1, false)
ExifTool.Get16s = util.getIntFn(ExifTool.Get16s, fastOrder, 2, true)
ExifTool.Get16u = util.getIntFn(ExifTool.Get16u, fastOrder, 2, false)
ExifTool.Get32s = util.getIntFn(ExifTool.Get32s, fastOrder, 4, true)
ExifTool.Get32u = util.getIntFn(ExifTool.Get32u, fastOrder, 4, false)
function ExifTool.GetFloat(dataPt, pos)  return ExifTool.DoUnpack(4, 'f', dataPt, pos) end
function ExifTool.GetDouble(dataPt, pos) return ExifTool.DoUnpackDbl('d', dataPt, pos) end
function ExifTool.Get16uRev(dataPt, pos) return ExifTool.DoUnpackRev('S', dataPt, pos) end
function ExifTool.Get32uRev(dataPt, pos) return ExifTool.DoUnpackRev('L', dataPt, pos) end

-- Uncommon utility routines to for reading binary data values
-- (upstream AUTOLOADs these from Writer.pl; the bodies are in Writer.lua)
function ExifTool.Get64s(dataPt, pos)
    return ExifTool.DoAutoLoad('Image::ExifTool::Get64s', dataPt, pos)
end

function ExifTool.Get64u(dataPt, pos)
    return ExifTool.DoAutoLoad('Image::ExifTool::Get64u', dataPt, pos)
end

function ExifTool.GetFixed64s(dataPt, pos)
    return ExifTool.DoAutoLoad('Image::ExifTool::GetFixed64s', dataPt, pos)
end

-- Decode extended 80-bit float used by Apple SANE and Intel 8087
-- (note: different than the IEEE standard 80-bit float)
function ExifTool.GetExtended(dataPt, pos)
    return ExifTool.DoAutoLoad('Image::ExifTool::GetExtended', dataPt, pos)
end

-- rationals may be a floating point number, 'inf' or 'undef'
function ExifTool.GetRational32s(dataPt, pos)
    ratNumer = ExifTool.Get16s(dataPt,pos)
    ratDenom = ExifTool.Get16s(dataPt, pos + 2)
    if not perlTruthy(ratDenom) then return perlTruthy(ratNumer) and 'inf' or 'undef' end
    -- round off to a reasonable number of significant figures
    return ExifTool.RoundFloat(ratNumer / ratDenom, 7)
end
function ExifTool.GetRational32u(dataPt, pos)
    ratNumer = ExifTool.Get16u(dataPt,pos)
    ratDenom = ExifTool.Get16u(dataPt, pos + 2)
    if not perlTruthy(ratDenom) then return perlTruthy(ratNumer) and 'inf' or 'undef' end
    return ExifTool.RoundFloat(ratNumer / ratDenom, 7)
end
function ExifTool.GetRational64s(dataPt, pos)
    ratNumer = ExifTool.Get32s(dataPt,pos)
    ratDenom = ExifTool.Get32s(dataPt, pos + 4)
    if not perlTruthy(ratDenom) then return perlTruthy(ratNumer) and 'inf' or 'undef' end
    return ExifTool.RoundFloat(ratNumer / ratDenom, 10)
end
function ExifTool.GetRational64u(dataPt, pos)
    ratNumer = ExifTool.Get32u(dataPt,pos)
    ratDenom = ExifTool.Get32u(dataPt, pos + 4)
    if not perlTruthy(ratDenom) then return perlTruthy(ratNumer) and 'inf' or 'undef' end
    return ExifTool.RoundFloat(ratNumer / ratDenom, 10)
end
function ExifTool.GetFixed16s(dataPt, pos)
    local val = ExifTool.Get16s(dataPt, pos) / 0x100
    return int(val * 1000 + (val<0 and -0.5 or 0.5)) / 1000
end
function ExifTool.GetFixed16u(dataPt, pos)
    return int((ExifTool.Get16u(dataPt, pos) / 0x100) * 1000 + 0.5) / 1000
end
function ExifTool.GetFixed32s(dataPt, pos)
    local val = ExifTool.Get32s(dataPt, pos) / 0x10000
    -- remove insignificant digits
    return int(val * 1e5 + (val>0 and 0.5 or -0.5)) / 1e5
end
function ExifTool.GetFixed32u(dataPt, pos)
    -- remove insignificant digits
    return int((ExifTool.Get32u(dataPt, pos) / 0x10000) * 1e5 + 0.5) / 1e5
end
-- Inputs: 0) value, 1) data ref, 2) offset
-- (dataPt/pos are optional, as upstream: with them the packed value is also
--  written in place, without them the packed string is simply returned)
function ExifTool.Set8s(val, dataPt, pos)  return ExifTool.DoPackStd('c', val, dataPt, pos) end
function ExifTool.Set8u(val, dataPt, pos)  return ExifTool.DoPackStd('C', val, dataPt, pos) end
function ExifTool.Set16u(val, dataPt, pos) return ExifTool.DoPackStd('S', val, dataPt, pos) end
function ExifTool.Set32u(val, dataPt, pos) return ExifTool.DoPackStd('L', val, dataPt, pos) end
-- (port: Set16u/Set32u as C closures over the upstream lines, as Get16u: an
--  integer value that fits, and no data or a carray of bytes with the value
--  inside it, in C -- util.setIntFn; everything else runs DoPackStd)
ExifTool.Set16u = util.setIntFn(ExifTool.Set16u, fastOrder, 2)
ExifTool.Set32u = util.setIntFn(ExifTool.Set32u, fastOrder, 4)
function ExifTool.Set16uRev(val, dataPt, pos) return ExifTool.DoPackRev('S', val, dataPt, pos) end

-- (Writer.pl's Set16s/Set32s, reached through AUTOLOAD like upstream)
function ExifTool.Set16s(val, dataPt, pos)
    return ExifTool.DoAutoLoad('Image::ExifTool::Set16s', val, dataPt, pos)
end

function ExifTool.Set32s(val, dataPt, pos)
    return ExifTool.DoAutoLoad('Image::ExifTool::Set32s', val, dataPt, pos)
end

--------------------------------------------------------------------------------
-- Get current byte order ('II' or 'MM')
function ExifTool.GetByteOrder() return currentByteOrder end

--------------------------------------------------------------------------------
-- Set byte ordering
-- Inputs: 0) 'MM'=motorola, 'II'=intel (will translate 'BigEndian', 'LittleEndian')
-- Returns: previous byte-order setting on success, or false ("0") on failure
function ExifTool.SetByteOrder(order)
    if type(order) == 'table' then
        -- tolerate the colon-method call form et:SetByteOrder(order)
        order = order[1]
    end

    if order == 'MM' then       -- big endian (Motorola)
        unpackStd = unpackMotorola
    elseif order == 'II' then   -- little endian (Intel)
        unpackStd = unpackIntel
    elseif perl.isMatch(order, '(?i)^Big') then
        order = 'MM'
        unpackStd = unpackMotorola
    elseif perl.isMatch(order, '(?i)^Little') then
        order = 'II'
        unpackStd = unpackIntel
    else
        -- (port: upstream returns 0; nil keeps the Lua callers' plain
        --  boolean tests -- `SetByteOrder(...) or return` -- reading as in Perl)
        return nil
    end
    -- (port: the unsigned codes follow %unpackStd -- perl.unpack's 'n'/'N' or
    --  'v'/'V', see Get8s)
    fastOrder[1] = unpackStd == unpackMotorola
    local val = unpack_('S','A ')
    local nativeOrder
    if val == 0x4120 then       -- big endian
        nativeOrder = 'MM'
    elseif val == 0x2041 then   -- little endian
        nativeOrder = 'II'
    else
        perl.warn(sprintf("Unknown native byte order! (pattern %x)\n",val))
        return nil
    end
    local oldOrder = currentByteOrder
    currentByteOrder = order  -- save current byte order

    -- swap bytes if our native CPU byte ordering is not the same as the EXIF
    swapBytes = (order ~= nativeOrder)
    -- (port: the signed codes read in the order DoUnpack's swap gives, see Get8s)
    fastOrder[2] = order == 'MM'

    -- little-endian ARM has big-endian words for doubles (thanks Riku Voipio)
    -- (Note: Riku's patch checked for '0ff3', but I think it should be 'f03f' since
    -- 1 is '000000000000f03f' on an x86 -- so check for both, but which is correct?)
    local pack1d = pack('d', 1)
    swapWords = (pack1d == "\0\0\x0f\xf3\0\0\0\0" or
                 pack1d == "\0\0\xf0\x3f\0\0\0\0")
    return oldOrder
end
-- (upstream initializes %unpackStd to Motorola order but leaves $swapBytes
--  unset until the first SetByteOrder call; the port sets both here)
ExifTool.SetByteOrder('MM')

--------------------------------------------------------------------------------
-- Change byte order
function ExifTool.ToggleByteOrder()
    ExifTool.SetByteOrder(ExifTool.GetByteOrder() == 'II' and 'MM' or 'II')
end

-- hash lookups for reading values from data
-- byte size for each format NAME (upstream %formatSize in ExifTool.pm)
formatSize = {
    ['int8s'] = 1,
    ['int8u'] = 1,
    ['int16s'] = 2,
    ['int16u'] = 2,
    ['int16uRev'] = 2,
    ['int32s'] = 4,
    ['int32u'] = 4,
    ['int32uRev'] = 4,
    ['int64s'] = 8,
    ['int64u'] = 8,
    ['rational32s'] = 4,
    ['rational32u'] = 4,
    ['rational64s'] = 8,
    ['rational64u'] = 8,
    ['fixed16s'] = 2,
    ['fixed16u'] = 2,
    ['fixed32s'] = 4,
    ['fixed32u'] = 4,
    ['fixed64s'] = 8,
    ['float'] = 4,
    ['double'] = 8,
    ['extended'] = 10,
    ['unicode'] = 2,
    ['complex'] = 8,
    ['string'] = 1,
    ['binary'] = 1,
    ['undef'] = 1,
    ['ifd'] = 4,
    ['ifd64'] = 8,
    ['ue7'] = 1,
    ['utf8'] = 1, -- (Exif 3.0)
}

readValueProc = {
    ['int8s'] = ExifTool.Get8s,
    ['int8u'] = ExifTool.Get8u,
    ['int16s'] = ExifTool.Get16s,
    ['int16u'] = ExifTool.Get16u,
    ['int16uRev'] = ExifTool.Get16uRev,
    ['int32s'] = ExifTool.Get32s,
    ['int32u'] = ExifTool.Get32u,
    ['int32uRev'] = ExifTool.Get32uRev,
    ['int64s'] = ExifTool.Get64s,
    ['int64u'] = ExifTool.Get64u,
    ['rational32s'] = ExifTool.GetRational32s,
    ['rational32u'] = ExifTool.GetRational32u,
    ['rational64s'] = ExifTool.GetRational64s,
    ['rational64u'] = ExifTool.GetRational64u,
    ['fixed16s'] = ExifTool.GetFixed16s,
    ['fixed16u'] = ExifTool.GetFixed16u,
    ['fixed32s'] = ExifTool.GetFixed32s,
    ['fixed32u'] = ExifTool.GetFixed32u,
    ['fixed64s'] = ExifTool.GetFixed64s,
    ['float'] = ExifTool.GetFloat,
    ['double'] = ExifTool.GetDouble,
    ['extended'] = ExifTool.GetExtended,
    ['ifd'] = ExifTool.Get32u,
    ['ifd64'] = ExifTool.Get64u,
}

-- lookup for all rational types
isRational = {
    ['rational32u'] = 1,
    ['rational32s'] = 1,
    ['rational64u'] = 1,
    ['rational64s'] = 1,
}

-- Byte size of a value format name (upstream FormatSize)
function ExifTool.FormatSize(format)
    return formatSize[format]
end

--------------------------------------------------------------------------------
-- Read value from binary data (with current byte ordering)
-- Inputs: 0) data reference, 1) value offset, 2) format string,
--         3) number of values (or undef to use all data),
--         4) valid data length relative to offset (or undef to use all data),
--         5) optional pointer to returned rational
--         6) (port: Lua has no wantarray -- true asks for upstream's list
--            context, see the return below)
-- Returns: converted value, or undefined if data isn't there, or empty string
--          if there were zero values, or list of values in list context
--          (port: the list is returned as an array; upstream's `return undef`
--           and `return ''` give the one-element lists (undef) and (''), so
--           those are {} and { '' }. The returned rational, `$$ratPt`, is
--           ratPt.rat)
function ExifTool.ReadValue(dataPt, offset, format, count, size, ratPt, wantarray)

    local len = formatSize[format]
    if not len then
        perl.warn('Unknown format ' .. perl.str(format))
        len = 1
    end
    if size == nil then size = #dataPt - offset end
    if not perlTruthy(count) then
        if count ~= nil or size < len then return wantarray and { '' } or '' end
        count = perl.int(size / len)
    end
    -- make sure entry is inside data
    if len * count > size then
        count = perl.int(size / len)     -- shorten count if necessary
        if count < 1 then return wantarray and { } or nil end    -- return undefined if no data
    end
    local vals = { }
    local proc = readValueProc[format]
    if not proc then
        -- handle undef/binary/string (also unsupported unicode/complex)
        vals[1] = substr(dataPt, offset, count * len)
        -- truncate string at null terminator if necessary
        if format == 'string' then vals[1] = vals[1]:gsub('\0.*', '') end
    elseif isRational[format] and ratPt then
        -- store rationals separately as string fractions
        local rat = { }
        while true do
            vals[#vals + 1] = proc(dataPt, offset)
            rat[#rat + 1] = perl.str(ratNumer) .. '/' .. perl.str(ratDenom)
            count = count - 1
            if count <= 0 then break end
            offset = offset + len
        end
        ratPt.rat = perl.join(' ', rat)
    else
        while true do
            vals[#vals + 1] = proc(dataPt, offset)
            count = count - 1
            if count <= 0 then break end
            offset = offset + len
        end
    end
    if wantarray then return vals end
    if #vals > 1 then return perl.join(' ', vals) end
    return vals[1]
end

--------------------------------------------------------------------------------
-- Decode string with specified encoding
-- Inputs: 0) ExifTool object ref, 1) string to decode
--         2) source character set name (undef for current Charset)
--         3) optional source byte order (2-byte and 4-byte fixed-width sets only)
--         4) optional destination character set (defaults to Charset setting)
--         5) optional destination byte order (2-byte and 4-byte fixed-width only)
-- Returns: string in destination encoding
-- Note: ExifTool ref may be undef if character both character sets are provided
--       (but in this case no warnings will be issued)
-- luacheck: ignore 212
function ExifTool.Decode(self, val, from, fromOrder, to, toOrder)
    if not from then from = self.OPTIONS.Charset end
    if not to then to = self and self.OPTIONS.Charset end
    local len = perl.length(val)
    if from ~= to and len and len > 0 then
        local Charset = require('lexiftool.Charset')
        local cs1 = Charset.csType[from]
        local cs2 = Charset.csType[to]
        if cs1 and cs2 and (cs2 & 0x002) == 0 then
            -- treat as straight ASCII if no character will need remapping
            if (cs1 | cs2) & 0x680 ~= 0 or perl.matches(val, [=[[\x80-\xff]]=]) then
                local uni = Charset.Decompose(self, val, from, fromOrder)
                val = Charset.Recompose(self, uni, to, toOrder)
            end
        elseif self then
            local set = cs1 and to or from
            if not self['DecodeWarn' .. set] then
                self:Warn('Unsupported character set (' .. set .. ')')
                self['DecodeWarn' .. set] = 1
            end
        end
    end
    return val
end

--------------------------------------------------------------------------------
-- Encode string (in Charset encoding) to specified encoding
-- Inputs: 0) ExifTool object ref, 1) string, 2) destination character set name,
--         3) optional destination byte order (2-byte and 4-byte fixed-width sets only)
-- Returns: string in specified encoding
function ExifTool.Encode(self, val, to, toOrder)
    return self:Decode(val, nil, nil, to, toOrder)
end

--------------------------------------------------------------------------------
-- Decode bit mask
-- Inputs: 0) value to decode, 1) Reference to hash for decoding (or undef)
--         2) optional bits per word (defaults to 32)
function ExifTool.DecodeBits(vals, lookup, bits)
    bits = bits or 32
    local bitList = {}
    local num = 0
    for w in perl.str(vals):gmatch('[^ \t\n\r\f\v]+') do
        -- (Perl's `$val & (1 << $i)` numifies the word: leading digits of a
        --  non-numeric string count, the rest is 0)
        local wval = perl.int(w)
        for i = 0, bits - 1 do
            if wval & (1 << i) ~= 0 then
                local n = i + num
                if not lookup then
                    bitList[#bitList + 1] = perl.str(n)
                elseif lookup[n] then
                    bitList[#bitList + 1] = lookup[n]
                else
                    bitList[#bitList + 1] = '[' .. n .. ']'
                end
            end
        end
        num = num + bits
    end
    if #bitList == 0 then return '(none)' end
    return table.concat(bitList, lookup and ', ' or ',')
end

--------------------------------------------------------------------------------
-- Validate an extracted image and repair if necessary
-- Inputs: 0) ExifTool object reference, 1) image reference, 2) tag name or key
-- Returns: image reference or undef if it wasn't valid
-- Note: should be called from RawConv, not ValueConv
-- (port: input 1 is the image data itself, and the (possibly repaired) data
--  is returned -- Lua cannot change it through a reference)
function ExifTool:ValidateImage(imagePt, tag)
    if imagePt == 'none' then return nil end
    local repaired
    if not (imagePt:find('^Binary data') or imagePt:find('^\255\216\255')) then
        -- the first byte of the preview of some Minolta cameras is wrong,
        -- so check for this and set it back to 0xff if necessary
        imagePt, repaired = imagePt:gsub('^.(\216\255\219)', '\255%1', 1)
        if repaired == 0 and not perlTruthy(self:Options('IgnoreMinorErrors')) then
            -- issue warning only if the tag was specifically requested
            -- (port: a call site that passes no tag cannot have been requested)
            if tag ~= nil and (self.REQ_TAG_LOOKUP or { })[lc(ExifTool.GetTagName(tag))] then
                self:Warn(tag .. ' is not a valid JPEG image', 1)
                return nil
            end
        end
    end
    return imagePt
end

--------------------------------------------------------------------------------
-- Validate a tag name argument (including group name and wildcards, etc)
-- Inputs: 0) tag name
-- Returns: true if tag name is valid
-- - a tag name may contain [-_A-Za-z0-9], but may not start with [-0-9]
-- - tag names may contain wildcards [?*], and end with a hash [#]
-- - may have group name prefixes (which may have family number prefix), separated by colons
-- - a group name may be zero or more characters
function ExifTool.ValidTagName(tag)
    return perl.isMatch(tag, [[^(([-\w]*|\d*\*):)*[_a-zA-Z?*][-\w?*]*#?$]])
end

--------------------------------------------------------------------------------
-- Generate a valid tag name based on the tag ID or name
-- Inputs: 0) tag ID or name
-- Returns: valid tag name
function ExifTool.MakeTagName(name)
    name = perl.tr(name, '-_a-zA-Z0-9', '', 'dc')    -- remove illegal characters
    name = perl.ucfirst(name)          -- capitalize first letter
    -- must at least 2 characters long and not start with - or 0-9-
    if perl.length(name) < 2 or perl.isMatch(name, '^[-0-9]') then name = 'Tag' .. name end
    return name
end

--------------------------------------------------------------------------------
-- Small string helpers
--------------------------------------------------------------------------------
--------------------------------------------------------------------------------
-- Make description from a tag name
-- Inputs: 0) tag name 1) optional tagID to add at end of description
-- Returns: description
function ExifTool.MakeDescription(tag, tagID)
    -- start with the tag name and force first letter to be upper case
    local desc = ucfirst(tag)
    -- translate underlines to spaces
    desc = desc:gsub('_', ' ')
    -- capitalize first words
    desc = desc:gsub(' ([a-z])', function(c) return ' ' .. uc(c) end)
    -- remove hex TagID from name (to avoid inserting spaces in the number)
    if not tagID then
        desc = desc:gsub(' (0x[%da-f]+)$', function(m)
            tagID = m
            return ''
        end)
    end
    -- put a space between lower/UPPER case and lower/number combinations
    desc = desc:gsub('([a-z])([A-Z%d])', '%1 %2')
    -- put a space between acronyms and words
    desc = desc:gsub('([A-Z])([A-Z][a-z])', '%1 %2')
    -- put spaces after numbers (if more than one character follows the number)
    desc = desc:gsub('(%d)([A-Z][^ \t\n\r\f\v])', '%1 %2')
    -- add TagID to description
    if tagID then desc = desc .. ' ' .. perl.str(tagID) end
    return desc
end

--------------------------------------------------------------------------------
-- Get descriptions for all tags in an array
-- Inputs: 0) ExifTool ref, 1) reference to list of tag keys
-- Returns: reference to hash lookup for descriptions
-- Note: Returned descriptions are NOT escaped by ESCAPE_PROC
function ExifTool:GetDescriptions(tags)
    local desc = { }
    local oldEscape = self.ESCAPE_PROC
    self.ESCAPE_PROC = nil
    for _, tag in ipairs(tags) do desc[tag] = self:GetDescription(tag) end  -- (local $_: tag)
    self.ESCAPE_PROC = oldEscape
    return desc
end

--------------------------------------------------------------------------------
-- Apply filter to value(s) if necessary
-- Inputs: 0) ExifTool ref, 1) filter expression, 2) reference to value to filter
-- Returns: true unless a filter returned undef; changes value if necessary
-- (port: Lua passes strings by value, so input 2 is the value itself and the
--  (possibly changed) value is the second result. Upstream evals the filter
--  as Perl code with the value in $_; the port understands a Lua function
--  (called with the value and the ExifTool object, returning the new value
--  or nil for undef) and a string of Perl code in the subset
--  perl.compileEdit translates (tr///, y///, s/// statements, the form the
--  exiftool documentation uses). Any other Perl code is treated like an
--  eval that fails to compile: $_ keeps its value.)
function ExifTool:Filter(filter, valPt)
    if filter == nil or valPt == nil then return 1, valPt end
    local rtnVal
    if perl.ref(valPt) == '' then
        local _ = valPt
        if type(_) == 'number' then _ = ExifTool.NumStr(_) end
        --### eval Filter ($_, $self)
        local fn = filter
        if type(filter) ~= 'function' then fn = perl.compileEdit(perl.str(filter)) end
        if fn then
            local ok, res = pcall(fn, _, self)
            -- (a failing eval leaves $_ as it was)
            if ok then _ = res end
        end
        if _ ~= nil then
            valPt = _
            rtnVal = 1
        end
    elseif perl.ref(valPt) == 'SCALAR' then
        local val = valPt.value -- make a copy to avoid filtering twice
        rtnVal, val = self:Filter(filter, val)
        local copy = { }
        for k, v in pairs(valPt) do copy[k] = v end
        copy.value = val
        valPt = copy
    elseif perl.ref(valPt) == 'ARRAY' then
        local val = { } -- make a copy to avoid filtering twice
        for k, v in ipairs(valPt) do
            local r
            r, val[k] = self:Filter(filter, v)
            if r then rtnVal = 1 end
        end
        valPt = val
    elseif perl.ref(valPt) == 'HASH' then
        local val = { } -- make a copy to avoid filtering twice
        for k, v in pairs(valPt) do val[k] = v end
        for _, k in ipairs(perl.keys(val)) do
            -- (the port's _ordered_keys_ list of a struct is no value)
            if k ~= '_ordered_keys_' then
                local r
                r, val[k] = self:Filter(filter, val[k])
                if r then rtnVal = 1 end
            end
        end
        valPt = val
    else
        rtnVal = 1
    end
    return rtnVal, valPt
end

--------------------------------------------------------------------------------
-- Return printable value
-- Inputs: 0) ExifTool object reference
--         1) value to print, 2) line length limit (undef defaults to 60, 0=unlimited)
-- Returns: Printable string
function ExifTool:Printable(outStr, maxLen)
    if outStr == nil then return '(undef)' end
    if type(outStr) == 'table' and outStr.ref == 'SCALAR' then
        return '(Binary data ' .. perl.length(outStr.value) .. ' bytes)'
    end
    outStr = (type(outStr) == 'number' and ExifTool.NumStr(outStr) or perl.str(outStr)):gsub('[\1-\31\127-\255]', '.')
    outStr = outStr:gsub('\0', '')
    local verbose = self.OPTIONS.Verbose
    if perl.num(verbose) < 4 then
        if perlTruthy(maxLen) then
            if maxLen < 20 then maxLen = 20 end -- minimum length is 20
        elseif maxLen ~= nil then
            maxLen = #outStr -- 0 is unlimited
        else
            maxLen = 60 -- default maximum is 60
        end
    else
        maxLen = #outStr
        -- limit to 2048 characters if verbose < 5
        if maxLen > 2048 and perl.num(verbose) < 5 then maxLen = 2048 end
    end
    -- limit length if necessary
    if #outStr > maxLen then outStr = substr(outStr, 0, maxLen - 6) .. '[snip]' end
    return outStr
end

--------------------------------------------------------------------------------
-- Convert date/time from Exif format
-- Inputs: 0) ExifTool object reference, 1) Date/time in EXIF format
-- Returns: Formatted date/time string
function ExifTool:ConvertDateTime(date)
    local fmt = self.OPTIONS.DateFormat
    local shift = self.OPTIONS.GlobalTimeShift
    if perlTruthy(shift) then
        -- (ExifTool.pm:6578-6620)
        shift = perl.str(shift)
        local offset = self.GLOBAL_TIME_OFFSET
        local g, t, dir, matches
        local Shift = require('lexiftool.Shift')
        local c1, _, c3, c4 = perl.matches(shift, [[(?i)^((\d?[A-Z][-\w]*\w:)*)([A-Z][-\w]*\w)([-+])]])
        if c1 then
            shift = perl.subst(shift, [[(?i)^((\d?[A-Z][-\w]*\w:)*)([A-Z][-\w]*\w)([-+])]], '')
            g, t, dir = c1, c3, (c4 == '-' and -1 or 1)
        else
            local sign = perl.matches(shift, [[^([-+])]])
            if sign then shift = shift:sub(2) end
            dir = (sign == '-') and -1 or 1
        end
        if not offset then
            offset = { }
            self.GLOBAL_TIME_OFFSET = offset
            -- (see forum16692 for a discussion about why this code was added)
            matches = { }
            if t then
                -- determine initial shift from specified tag
                for key in pairs(self.VALUE) do
                    if perl.isMatchDyn(key, '(?i)^' .. t .. '( \\(|$)') then matches[#matches + 1] = key end
                end
                tsort(matches)
                if g ~= '' and #matches > 0 then
                    g = g:gsub(':$', '')
                    matches = self:GroupMatches(g, matches, true)
                end
            end
            if #matches == 0 and self.TAGS_FROM_FILE and self.OPTIONS.RequestTags then
                -- determine initial shift from first requested date/time tag
                local reqDate = { }
                for _, r in ipairs(self.OPTIONS.RequestTags) do
                    if perl.matches(r, [[(?i)date]]) then reqDate[#reqDate + 1] = r end
                end
                while #reqDate > 0 do
                    t = table.remove(reqDate, 1)
                    matches = { }
                    for key in pairs(self.VALUE) do
                        if perl.isMatchDyn(key, '(?i)^' .. t .. '( \\(|$)') then matches[#matches + 1] = key end
                    end
                    tsort(matches)
                    local ti = self.TAG_INFO
                    while #matches > 0 do
                        -- select the first tag that calls this routine in its PrintConv
                        -- (upstream tests the PrintConv *string* against
                        --  /ConvertDateTime/; ported PrintConvs are Lua
                        --  functions, so the date/time ones carry no such
                        --  text -- a function PrintConv counts as a candidate)
                        local pc = ti[matches[1]] and ti[matches[1]].PrintConv
                        if pc and (type(pc) == 'function' or
                            (type(pc) == 'string' and pc:find('ConvertDateTime', 1, true))) then
                            reqDate = { }
                            break
                        end
                        table.remove(matches, 1)
                    end
                end
            end
            if #matches > 0 then
                local val = self:GetValue(matches[1], 'ValueConv')
                if val ~= nil then Shift.ShiftTime(perl.str(val), shift, dir, offset) end
            end
        end
        local shifted = Shift.ShiftTime(perl.str(date), shift, dir, offset)
        if shifted then date = shifted end
    end
    -- only convert date if a format was specified and the date is recognizable
    if perlTruthy(fmt) then
        -- separate time zone if it exists
        date = perl.str(date)
        local tz = perl.matches(date, [[([-+]\d{2}:\d{2}|Z)$]])
        if tz then date = perl.subst(date, [[([-+]\d{2}:\d{2}|Z)$]], '') end
        -- a few cameras use incorrect date/time formatting:
        -- - slashes instead of colons in date (RolleiD330, ImpressCam)
        -- - date/time values separated by colon instead of space (Polariod, Sanyo, Sharp, Vivitar)
        -- - single-digit seconds with leading space (HP scanners)
        local a = { perl.reverse(table.unpack(perl.findAll(date, [[\d+]]))) }  -- be very flexible about date/time format
        for i = 1, #a do a[i] = perl.num(a[i]) end     -- (numeric from here on, as Perl uses them)
        if #a > 0 and a[#a] >= 1000 and a[#a] < 3000 then
            while #a > 6 do table.remove(a, 1) end      -- remove superfluous entries
            while #a < 3 do table.insert(a, 1, 1) end   -- add month and day if necessary
            while #a < 6 do table.insert(a, 1, 0) end   -- add h,m,s if necessary
            a[5] = a[5] - 1                 -- base month is 1
            -- parse our %f fractional seconds first (and round up seconds if necessary)
            -- - if there are multiple %f codes, they all get the same number of digits as the first
            local neg, dig = perl.matches(fmt, [[%(-?)\.?(\d*)f]])
            if neg then
                local frac = perl.matches(date, [[(\.\d+)]]) or ''
                if not perlTruthy(frac) then
                    if perlTruthy(dig) then frac = '.' .. string.rep('0', perl.num(dig)) end
                elseif #dig > 0 then
                    if perl.num(dig) + 1 > #frac then
                        frac = frac .. string.rep('0', perl.num(dig) + 1 - #frac)
                    elseif perl.num(dig) + 1 < #frac then
                        frac = sprintf('%.' .. dig .. 'f', frac)
                        while true do -- luacheck: ignore 512 (upstream's while ends in `last` on every path)
                            local d = perl.matches(frac, [[^(\d)]])
                            if d then frac = perl.subst(frac, [[^(\d)]], '') end
                            if not (d and d ~= '0') then break end
                            -- this is a pain, but we must round up to the next second
                            a[1] = a[1] + 1
                            if a[1] < 60 then break end
                            a[1] = 0
                            a[2] = a[2] + 1
                            if a[2] < 60 then break end
                            a[2] = 0
                            a[3] = a[3] + 1
                            if a[3] < 24 then break end
                            a[3] = 0
                            local Shift = require('lexiftool.Shift')
                            a[4] = a[4] + 1
                            if a[4] <= Shift.DaysInMonth(a[5] + 1, a[6]) then break end
                            a[4] = 1
                            a[5] = a[5] + 1
                            if a[5] < 12 then break end
                            a[5] = 0
                            a[6] = a[6] + 1
                            break -- (this was a goto)
                        end
                    end
                end
                if perlTruthy(neg) then frac = perl.subst(frac, [[^\.]], '') end
                -- (function replacement: `$1$2$frac` interpolates a value, not
                --  a replacement template; the inner `(%%)` is non-capturing
                --  here, as below)
                fmt = perl.subst(fmt, [[(^|[^%])((?:%%)*)%-?\.?\d*f]],
                    function(c1, c2) return (c1 or '') .. (c2 or '') .. frac end, 'g')
            end
            -- parse %z and %s ourself (to handle time zones properly)
            if perl.isMatch(fmt, '%:?[sz]') then
                -- use system time zone unless otherwise specified
                if not perlTruthy(tz) then tz = ExifTool.TimeZoneString(a, ExifTool.TimeLocal(table.unpack(a, 1, 6))) end
                -- remove colon, setting to UTC if time zone is not numeric
                if not (perlTruthy(tz) and perl.isMatch(tz, [[^[-+]\d{2}:\d{2}$]])) then tz = '+00:00' end
                -- (function replacements: `$1$2$tz` interpolates a value, not a
                --  replacement template; upstream's inner `(%%)` is never used, so
                --  it is non-capturing here, which keeps every group set)
                local function insert(c1, c2) return (c1 or '') .. (c2 or '') .. tz end
                fmt = perl.subst(fmt, [[(^|[^%])((?:%%)*)%:z]], insert, 'g')     -- convert '%:z' format codes
                tz = perl.subst(tz, ':', '')
                fmt = perl.subst(fmt, [[(^|[^%])((?:%%)*)%z]], insert, 'g')      -- convert '%z' format codes
                if perl.isMatch(fmt, '%s') then
                    -- calculate seconds since the Epoch, UTC
                    local ntz = perl.num(tz)
                    local s = perl.timegm(table.unpack(a, 1, 6)) - 60 * (ntz - perl.int(ntz / 100) * 40)
                    fmt = perl.subst(fmt, [[(^|[^%])((?:%%)*)%s]],
                        function(c1, c2) return (c1 or '') .. (c2 or '') .. perl.str(s) end, 'g')   -- convert '%s' format codes
                end
            end
            a[6] = a[6] - 1900  -- strftime year starts from 1900
            date = strftime(fmt, table.unpack(a, 1, 6))  -- generate the formatted date/time
            -- apparently strftime can set the UTF-8 flag (argh!), so reset this if necessary
            if perl.isMatch(fmt, '[\x80-\xff]') then date = require('lexiftool.Writer').Sanitize(self, date) end
        elseif perlTruthy(self.OPTIONS.StrictDate) then
            date = nil
        end
    end
    return date
end

-- Print conversion for time span value
-- Inputs: 0) time ticks, 1) number of seconds per tick (default 1)
-- Returns: readable time
function ExifTool.ConvertTimeSpan(val, mult)
    if ExifTool.IsFloat(val) and perl.num(val, '!=') ~= 0 then
        if perlTruthy(mult) then val = val * mult end
        if val < 60 then
            val = perl.str(val) .. ' seconds'
        elseif val < 3600 then
            local fmt = (perlTruthy(mult) and mult >= 60) and '%d' or '%.1f'
            local s = (perl.num(val, '==') == 60 and perlTruthy(mult)) and '' or 's'
            val = sprintf(fmt .. ' minute' .. s, val / 60)
        elseif val < 24 * 3600 then
            val = sprintf('%.1f hours', val / 3600)
        else
            val = sprintf('%.1f days', val / (24 * 3600))
        end
    end
    return val
end

--------------------------------------------------------------------------------
-- Patched timelocal() that fixes ActivePerl timezone bug
-- Inputs/Returns: same as timelocal()
-- Notes: must 'require Time::Local' before calling this routine.
-- Also note that year should be full year, and not relative to 1900 as with localtime
function ExifTool.TimeLocal(...)
    local tm = perl.timelocal(...)
    if perl.osname() == 'MSWin32' then
        -- patch for ActivePerl timezone bug
        local t2 = localtime(tm)
        t2[6] = t2[6] + 1900
        local t2v = perl.timelocal(table.unpack(t2, 1, 6))
        -- adjust timelocal() return value to be consistent with localtime()
        tm = tm + tm - t2v
    end
    return tm
end

--------------------------------------------------------------------------------
-- Get time zone in minutes
-- Inputs: 0) localtime array ref, 1) gmtime array ref
-- Returns: time zone offset in minutes
-- (port: the arrays are Lua lists, read 0-based through perl.at as Perl's
--  $$tm[N]; an element is undef, read through perl.num as 0, where the array
--  is the empty list a time beyond Perl's bounds gives)
function ExifTool.GetTimeZone(tm, gm)
    local at, num = perl.at, perl.num
    -- compute the number of minutes between localtime and gmtime
    local min = num(at(tm, 2)) * 60 + num(at(tm, 1)) - (num(at(gm, 2)) * 60 + num(at(gm, 1)))
    if num(at(tm, 3)) ~= num(at(gm, 3)) then
        -- account for case where one date wraps to the first of the next month
        if abs(at(tm, 3) - at(gm, 3)) ~= 1 then gm[4] = at(tm, 3) - (at(tm, 3) == 1 and 1 or -1) end
        -- adjust for the +/- one day difference
        min = min + (at(tm, 3) - at(gm, 3)) * 24 * 60
    end
    -- MirBSD patch to round to the nearest 30 minutes because
    -- it includes leap seconds in localtime but not gmtime
    if perl.osname() == 'mirbsd' then min = perl.int(min / 30 + (min > 0 and 0.5 or -0.5)) * 30 end
    return min
end

--------------------------------------------------------------------------------
-- Get time zone string
-- Inputs: 0) time zone offset in minutes
--     or  0) localtime array ref, 1) corresponding time value
-- Returns: time zone string ("+/-HH:MM")
--
-- Format a timezone offset given in minutes as '+HH:MM'/'-HH:MM' (upstream
-- TimeZoneString)
function ExifTool.TimeZoneString(min, time)
    if type(min) == 'table' then
        local gm = gmtime(time)
        min = ExifTool.GetTimeZone(min, gm)
    end
    min = perl.num(min)     -- (Perl's `$min < 0` numifies: Perl code passes strings)
    local sign = '+'
    if min < 0 then sign = '-'; min = -min end
    min = int(min + 0.5) -- round off to nearest minute
    local h = int(min / 60)
    return sprintf('%s%.2d:%.2d', sign, h, min - h * 60)
end

--------------------------------------------------------------------------------
-- Convert Unix time to EXIF date/time string
-- Inputs: 0) Unix time value, 1) non-zero to convert to local time, 2) number of
--         digits after the decimal for fractional seconds, negative to trim
--         trailing zeros, or undef to use SystemTimeRes
-- Returns: EXIF date/time string (with timezone for local times)
--
function ExifTool.ConvertUnixTime(time, toLocal, dec)
    time = perl.num(time)
    if time == 0 then return '0000:00:00 00:00:00' end
    local tm, tz, trim
    if dec == nil then
        dec = ExifTool.static_vars.SystemTimeRes
        if not perlTruthy(dec) then dec = 0 end
    end
    dec = perl.num(dec)
    if dec < 0 then dec = -dec; trim = true end
    local itime = perl.int(time)
    local frac = time - itime
    if frac < 0 then frac = frac + 1; itime = itime - 1 end
    dec = sprintf('%.*f', dec, frac)
    -- remove number before decimal and increment integer time if necessary
    local lead = perl.matches(dec, [[^(\d)]])
    if lead then
        dec = perl.subst(dec, [[^(\d)]], '')
        if lead == '1' then itime = itime + 1 end
    end
    if trim then dec = perl.subst(dec, [[\.?0+$]], '') end    -- trim trailing zeros if specified
    if not perlTruthy(toLocal) then
        tm = gmtime(itime)
        tz = ''
    elseif perlTruthy(ExifTool.static_vars.KeepUTCTime) then
        tm = gmtime(itime)
        tz = 'Z'
    else
        tm = localtime(itime)
        tz = ExifTool.TimeZoneString(tm, itime)
    end
    local str = sprintf('%4d:%.2d:%.2d %.2d:%.2d:%.2d' .. dec .. '%s',
                        perl.num(tm[6]) + 1900, perl.num(tm[5]) + 1, tm[4], tm[3], tm[2], tm[1], tz)
    return str
end

--------------------------------------------------------------------------------
-- Get Unix time from EXIF-formatted date/time string with optional timezone
-- Inputs: 0) EXIF date/time string, 1) non-zero if time is local, or 2 to assume UTC
-- Returns: Unix time (seconds since 0:00 GMT Jan 1, 1970) or undefined on error
-- (Time::Local's timegm/timelocal croak on out-of-range fields, and like
--  upstream that die is not caught here but by the caller's eval)
function ExifTool.GetUnixTime(timeStr, isLocal)
    if perl.str(timeStr) == '0000:00:00 00:00:00' then return 0 end
    local tm = { perl.matches(timeStr, [[^(\d+)[-:](\d+)[-:](\d+)\s+(\d+):(\d+):(\d+)(.*)]]) }
    if #tm ~= 8 then return nil end     -- (7 captures, then the end offset)
    tm[8] = nil
    local tzStr, tzSec = table.remove(tm), 0
    -- use specified timezone offset (if given) instead of local system time
    -- if we are converting a local time value
    if perlTruthy(isLocal) then
        if perl.isMatch(tzStr, [[(?i)(?:Z|([-+])(\d+):(\d+))]]) then
            local c1, c2, c3 = perl.matches(tzStr, [[(?i)(?:Z|([-+])(\d+):(\d+))]])
            -- use specified timezone if one exists
            if perlTruthy(c1) then tzSec = (perl.num(c2) * 60 + perl.num(c3)) * (c1 == '-' and -60 or 60) end
            isLocal = nil -- convert using GMT corrected for specified timezone
        elseif perl.str(isLocal) == '2' then
            isLocal = nil
        end
    end
    tm[2] = perl.num(tm[2]) - 1     -- convert month
    -- change to order required by timelocal()
    tm[1], tm[2], tm[3], tm[4], tm[5], tm[6] = tm[6], tm[5], tm[4], tm[3], tm[2], tm[1]
    local val
    if perlTruthy(isLocal) then
        val = ExifTool.TimeLocal(table.unpack(tm, 1, 6))
    else
        val = perl.timegm(table.unpack(tm, 1, 6)) - tzSec
    end
    -- handle fractional seconds
    if perlTruthy(tzStr) then
        local frac = perl.matches(tzStr, [[^(\.\d+)]])
        if frac then val = val + perl.num(frac) end
    end
    return val
end

--------------------------------------------------------------------------------
-- Write path: the routines upstream AUTOLOADs from Writer.pl are reached
-- through these thin methods; their bodies live in Writer.lua.
--------------------------------------------------------------------------------

--------------------------------------------------------------------------------
-- Get list of all deletable group names
-- (upstream AUTOLOADs it from Writer.pl; the body is in Writer.lua)
function ExifTool.GetDeleteGroups()
    return ExifTool.DoAutoLoad('Image::ExifTool::GetDeleteGroups')
end

-- Set the value to write for a tag. Upstream has no separate ExifTool::
-- SetNewValue -- SetNewValue lives in Image::ExifTool::Writer -- so this is a
-- thin alias for the faithful Writer.SetNewValue port (Writer.lua). The CLI
-- (main.lua), the test harness and SetNewValuesFromFile all call through this
-- method, so keeping it on ExifTool preserves those call sites unchanged.
function ExifTool:SetNewValue(tag, value, opts)
    return ExifTool.DoAutoLoad('Image::ExifTool::SetNewValue', self, tag, value, opts)
end

-- Save new values for subsequent restore
-- (upstream AUTOLOADs it from Writer.pl; the body is in Writer.lua)
function ExifTool:SaveNewValues()
    return ExifTool.DoAutoLoad('Image::ExifTool::SaveNewValues', self)
end

-- Restore new values to last saved state
-- (upstream AUTOLOADs it from Writer.pl; the body is in Writer.lua)
function ExifTool:RestoreNewValues()
    return ExifTool.DoAutoLoad('Image::ExifTool::RestoreNewValues', self)
end

-- Get new value(s) for tag
-- (upstream AUTOLOADs it from Writer.pl; the body is in Writer.lua, which
--  returns the new value hash as second result and takes `wantarray`)
function ExifTool:GetNewValue(tag, wantarray)
    return ExifTool.DoAutoLoad('Image::ExifTool::GetNewValue', self, tag, wantarray)
end

-- Validate an image for writing (upstream Writer.pl CheckImage), likewise a
-- thin alias; WriteCheck calls it as `$self->CheckImage(\$val)`.
function ExifTool:CheckImage(valPtr)
    return ExifTool.DoAutoLoad('Image::ExifTool::CheckImage', self, valPtr)
end

-- Count the number of new values set. Upstream has this in Writer.pl, so this
-- is the same thin alias pattern as SetNewValue above.
-- Returns: 0) number of new values, 1) number of WritePseudo tags among them
function ExifTool:CountNewValues()
    return ExifTool.DoAutoLoad('Image::ExifTool::CountNewValues', self)
end

-- Set the filesystem time from the FileModifyDate tag (upstream Writer.pl
-- SetFileModifyDate), likewise a thin alias.
function ExifTool:SetFileModifyDate(file, originalTime, tag, isUnixTime)
    return ExifTool.DoAutoLoad('Image::ExifTool::SetFileModifyDate', self, file, originalTime, tag, isUnixTime)
end

-- Set file permissions, group/user id and various MDItem tags from new tag
-- values (upstream AUTOLOADs it from Writer.pl; the body is in Writer.lua)
function ExifTool:SetSystemTags(file)
    return ExifTool.DoAutoLoad('Image::ExifTool::SetSystemTags', self, file)
end

-- Check to see if these are the same file
-- (upstream AUTOLOADs it from Writer.pl; the body is in Writer.lua)
function ExifTool:IsSameFile(file, file2)
    return ExifTool.DoAutoLoad('Image::ExifTool::IsSameFile', self, file, file2)
end

-- Change file name and/or directory from the FileName and Directory tags
-- (upstream Writer.pl SetFileName), likewise a thin alias.
function ExifTool:SetFileName(file, newName, opt, usedFlag)
    return ExifTool.DoAutoLoad('Image::ExifTool::SetFileName', self, file, newName, opt, usedFlag)
end

-- Maintain backward compatibility for old GetNewValues function name
-- (upstream Writer.pl GetNewValues; the exiftool script calls it by this name)
function ExifTool:GetNewValues(tag, wantarray)
    return ExifTool.DoAutoLoad('Image::ExifTool::GetNewValues', self, tag, wantarray)
end

-- Check to see if a tag is writable (upstream Writer.pl IsWritable)
-- Returns: true if writable, 0 if not writable, undef if unknown tag
function ExifTool.IsWritable(tag)
    return ExifTool.DoAutoLoad('Image::ExifTool::IsWritable', tag)
end

-- Get list of tag names (upstream Writer.pl GetAllTags, one of the :Public
-- functions the exiftool script imports)
-- Inputs: 0) [optional] group from which tags are required
-- Returns: tag list (sorted alphabetically)
function ExifTool.GetAllTags(group)
    return ExifTool.DoAutoLoad('Image::ExifTool::GetAllTags', group)
end

-- Get list of writable tag names (upstream Writer.pl GetWritableTags, :Public)
-- Inputs: 0) [optional] group from which writable tags are required
-- Returns: tag list (sorted alphabetically)
function ExifTool.GetWritableTags(group)
    return ExifTool.DoAutoLoad('Image::ExifTool::GetWritableTags', group)
end

-- Get list of all group names (upstream Writer.pl GetAllGroups, :Public; the
-- exiftool script calls it as a method, `$mt->GetAllGroups($family)`)
-- Inputs: 0) [optional] ExifTool ref, 1) Group family number
-- Returns: List of group names (sorted alphabetically)
function ExifTool:GetAllGroups(family)
    return ExifTool.DoAutoLoad('Image::ExifTool::GetAllGroups', self, family)
end

--------------------------------------------------------------------------------
-- Encode file name for calls to system i/o routines
-- Inputs: 0) ExifTool ref, 1) file name in CharsetFileName encoding,
--         2) flag to force conversion even if no special characters
-- Returns: true if Windows Unicode routines should be used (in which case
--          the file name will be encoded as a null-terminated UTF-16LE string)
-- (port: upstream recodes the name in place, `$_[1] = ...`; here the
--  possibly recoded name is the second return value. The Win32API::File
--  calls of lexiftool.sys take UTF-8 and widen it themselves, so the wide
--  name is UTF-8 rather than null-terminated UTF-16LE.)

--------------------------------------------------------------------------------
-- Print conversion for file size
-- Inputs: 0) file size in bytes, 1) optional ExifTool ref
-- Returns: converted file size
function ExifTool.ConvertFileSize(val, et)
    local n = perl.num(val)    -- (Perl compares and divides numerically, but prints $val as is)
    if et and et.OPTIONS.ByteUnit == 'Binary' then
        if n < 2048 then return val .. ' bytes' end
        if n < 10240 then return sprintf('%.1f KiB', n / 1024) end
        if n < 2097152 then return sprintf('%.0f KiB', n / 1024) end
        if n < 10485760 then return sprintf('%.1f MiB', n / 1048576) end
        if n < 2147483648 then return sprintf('%.0f MiB', n / 1048576) end
        if n < 10737418240 then return sprintf('%.1f GiB', n / 1073741824) end
        return sprintf('%.0f GiB', n / 1073741824)
    end
    if n < 2000 then return val .. ' bytes' end
    if n < 10000 then return sprintf('%.1f kB', n / 1000) end
    if n < 2000000 then return sprintf('%.0f kB', n / 1000) end
    if n < 10000000 then return sprintf('%.1f MB', n / 1000000) end
    if n < 2000000000 then return sprintf('%.0f MB', n / 1000000) end
    if n < 10000000000 then return sprintf('%.1f GB', n / 1000000000) end
    return sprintf('%.0f GB', n / 1000000000)
end

--------------------------------------------------------------------------------
-- Convert seconds to duration string (handles negative durations)
-- Inputs: 0) floating point seconds
-- Returns: duration string in form "S.SS s", "H:MM:SS" or "DD days HH:MM:SS"
function ExifTool.ConvertDuration(time)
    if not ExifTool.IsFloat(time) then return time end
    if perl.num(time, '==') == 0 then return '0 s' end
    local sign
    if time > 0 then sign = '' else time = -time; sign = '-' end
    if time < 30 then return sprintf(sign .. '%.2f s', time) end
    time = time + 0.5   -- to round off to nearest second
    local h = perl.int(time / 3600)
    time = time - h * 3600
    local m = perl.int(time / 60)
    time = time - m * 60
    if h > 24 then
        local d = perl.int(h / 24)
        h = h - d * 24
        sign = sign .. d .. ' days '
    end
    return sprintf(sign .. '%d:%.2d:%.2d', h, m, perl.int(time))
end

--------------------------------------------------------------------------------
-- Print conversion for bitrate values
-- Inputs: 0) bitrate in bits per second
-- Returns: human-readable bitrate string
-- Notes: returns input value without formatting if it isn't numerical
function ExifTool.ConvertBitrate(bitrate)
    if not ExifTool.IsFloat(bitrate) then return bitrate end
    local units = { 'bps', 'kbps', 'Mbps', 'Gbps' }
    local i = 1
    while true do
        local unit = units[i]
        i = i + 1
        if bitrate >= 1000 and units[i] then
            bitrate = bitrate / 1000
        else
            local fmt = bitrate < 100 and '%.3g %s' or '%.0f %s'
            return sprintf(fmt, bitrate, unit)
        end
    end
end

--------------------------------------------------------------------------------
-- Convert file name for printing
-- Inputs: 0) ExifTool ref, 1) file name in CharsetFileName character set
-- Returns: converted file name in external character set
function ExifTool:ConvertFileName(val)
    local enc = self.OPTIONS.CharsetFileName
    if perlTruthy(enc) then val = self:Decode(val, enc) end
    return val
end

--------------------------------------------------------------------------------
-- Inverse conversion for file name (encode in CharsetFileName)
-- Inputs: 0) ExifTool ref, 1) file name in external character set
-- Returns: file name in CharsetFileName character set
function ExifTool:InverseFileName(val)
    local enc = self.OPTIONS.CharsetFileName
    if perlTruthy(enc) then val = self:Encode(val, enc) end
    val = perl.tr(val, [[\\]], '/')  -- make sure we are using forward slashes
    return val
end

--------------------------------------------------------------------------------
-- Get new file path name
-- (upstream AUTOLOADs it from Writer.pl; the body is in Writer.lua)
function ExifTool.GetNewFileName(oldName, newName)
    return ExifTool.DoAutoLoad('Image::ExifTool::GetNewFileName', oldName, newName)
end

--------------------------------------------------------------------------------
-- File type tables
--------------------------------------------------------------------------------

-- lookup for all recognized file types, in the order we test unknown files
-- Notes: 1) There is no need to test for like types separately.  Just check
-- for one type from each group and set the appropriate extension for the type
-- 2) Put types with weak file signatures at end of list to avoid false matches
-- 3) PLIST must be in this list for the binary PLIST format, although it may
--    cause a file to be checked twice for XML
fileTypes = {
    'JPEG', 'EXV', 'CRW', 'DR4', 'TIFF', 'GIF', 'MRW', 'RAF', 'X3F', 'JP2',
    'PNG', 'MIE', 'MIFF', 'PS', 'PDF', 'PSD', 'XMP', 'BMP', 'WPG', 'BPG',
    'PPM', 'WV', 'RIFF', 'AIFF', 'ASF', 'MOV', 'MPEG', 'Real', 'SWF', 'PSP',
    'FLV', 'OGG', 'FLAC', 'APE', 'MPC', 'MKV', 'MXF', 'DV', 'PMP', 'IND',
    'PGF', 'ICC', 'ITC', 'FLIR', 'FLIF', 'FPF', 'LFP', 'HTML', 'VRD', 'RTF',
    'FIT', 'FITS', 'XISF', 'XCF', 'DSF', 'DSS', 'QTIF', 'FPX', 'PICT', 'ZIP',
    'GZIP', 'PLIST', 'RAR', '7Z', 'BZ2', 'CZI', 'TAR', 'EXE', 'EXR', 'HDR',
    'CHM', 'LNK', 'WMF', 'AVC', 'DEX', 'DPX', 'RAW', 'Font', 'JUMBF', 'RSRC',
    'M2TS', 'MacOS', 'PHP', 'PCX', 'DCX', 'DWF', 'DWG', 'DXF', 'WTV',
    'Torrent', 'VCard', 'LRI', 'R3D', 'AA', 'PDB', 'PFM2', 'MRC', 'LIF',
    'JXL', 'MOI', 'ISO', 'ALIAS', 'PCAP', 'JSON', 'MP3', 'KVAR', 'TNEF',
    'DICOM', 'PCD', 'NKA', 'ICO', 'TXT', 'AAC',
}
ExifTool.fileTypes = fileTypes
ExifTool.noWriteFile = noWriteFile

--------------------------------------------------------------------------------
-- Limit length of long values (to be used in PrintConv)
-- Inputs: 0) string value, 1) ExifTool ref
-- Returns: length-limited value
function ExifTool.LimitLongValues(str, et)
    str = ExifTool.NumStr(str)
    local lim = et and et.OPTIONS.LimitLongValues
    if #str > perl.num(lim) and perl.num(lim) >= 5 then
        str = substr(str, 0, perl.num(lim) - 5) .. '[...]'
    end
    return str
end

--------------------------------------------------------------------------------
-- Save information for HTML dump
-- Inputs: 0) ExifTool hash ref, 1) start offset, 2) data size
--         3) comment string, 4) tool tip (or SAME), 5) flags, 6) IFD name
-- (port: a [start,end+1] pair of SkipData is the Lua list {start, end+1})
function ExifTool:HDump(pos, len, com, tip, flg, ifd)
    if not self.HTML_DUMP then return end
    if perlTruthy(self.BASE) then pos = pos + self.BASE end
    -- skip structural data blocks which have been removed from the middle of this dump
    -- (SkipData list contains ordered [start,end+1] offsets to skip)
    if self.SkipData then
        local end_ = pos + len
        for _, skip in ipairs(self.SkipData) do
            if end_ <= skip[1] then break end
            if pos >= skip[2] then pos = pos + skip[2] - skip[1] goto next end
            if pos ~= skip[1] then
                self.HTML_DUMP:Add(pos, skip[1]-pos, com, tip, flg, ifd)
                len = len - (skip[1] - pos)
                tip = 'SAME'
            end
            pos = skip[2]
            ::next::
        end
    end
    self.HTML_DUMP:Add(pos, len, com, tip, flg, ifd)
end

--------------------------------------------------------------------------------
-- Dump trailer information
-- (upstream AUTOLOADs it from Writer.pl; the body is in Writer.lua)
function ExifTool:DumpTrailer(dirInfo)
    return ExifTool.DoAutoLoad('Image::ExifTool::DumpTrailer', self, dirInfo)
end

--------------------------------------------------------------------------------
-- Dump unknown trailer information
-- (upstream AUTOLOADs it from Writer.pl; the body is in Writer.lua)
function ExifTool:DumpUnknownTrailer(dirInfo)
    return ExifTool.DoAutoLoad('Image::ExifTool::DumpUnknownTrailer', self, dirInfo)
end

--------------------------------------------------------------------------------
-- Print verbose tag information
-- (upstream AUTOLOADs it from Writer.pl; the body is in Writer.lua)
function ExifTool:VerboseInfo(tagID, tagInfo, parms)
    return ExifTool.DoAutoLoad('Image::ExifTool::VerboseInfo', self, tagID, tagInfo, parms)
end


-- MD5 availability, matching the harness HAS_MD5 flag (Digest::MD5 in
-- upstream); backed by the `digest` rock.
function ExifTool.hasMD5(_self)
    return true
end

-- Raw 16-byte MD5 digest of s (matching Perl's Digest::MD5::md5()), over
-- the `digest` rock; s may be a string or a byte carray.
function ExifTool.md5(_self, s)
    local digest = require('digest')
    return digest.md5(s)
end

-- SHA-256 availability, matching upstream's `eval { require Digest::SHA }`
-- (PDF.pm, for AESV3's Rev-5/6 GetHash path); backed by the `digest` rock.
function ExifTool.hasSHA256(_self)
    return true
end

-- Raw SHA-256/SHA-384/SHA-512 digests of s (matching Perl's
-- Digest::SHA::sha256()/sha384()/sha512()), over the `digest` rock;
-- s may be a string or a byte carray.
function ExifTool.sha256(_self, s)
    local digest = require('digest')
    return digest.sha256(s)
end

function ExifTool.sha384(_self, s)
    local digest = require('digest')
    return digest.sha384(s)
end

function ExifTool.sha512(_self, s)
    local digest = require('digest')
    return digest.sha512(s)
end

-- Digest::SHA->new($alg) for the one upstream caller that hashes
-- incrementally with a run-time algorithm choice (PDF.pm GetHash) and for
-- ExtractInfo's ImageDataHash object. The `digest` rock's digest object has
-- Digest::SHA's interface: add($data, ...), digest() and hexdigest(), which
-- reset the object as upstream's do.
-- Inputs: 0) algorithm (256, 384 or 512; a number or, as Digest::SHA
--            takes it too, the digit string)
-- Returns: digest object with add(), digest(), hexdigest() and reset() methods
function ExifTool.DigestSHA(alg)
    local digest = require('digest')
    return digest.new('sha' .. perl.str(alg))
end

-- Digest::MD5->new, for ExtractInfo's ImageDataHash object: the `digest`
-- rock's incremental MD5 object, with Digest::MD5's add($data, ...),
-- digest()/hexdigest() (both reset the object) and reset().
-- Returns: digest object with add(), digest(), hexdigest() and reset() methods
function ExifTool.DigestMD5()
    local digest = require('digest')
    return digest.new('md5')
end

-- $$self{ImageDataHash}, the digest object of the ImageDataHash tag, has the
-- name of the ImageDataHash method (Writer.pl).  A field of the object
-- would hide the method, so the digest is stored wrapped: the wrapper
-- forwards add/hexdigest/digest to the digest, and a call through it
-- (`$self->ImageDataHash($raf, ...)` -> `self:ImageDataHash(raf, ...)`) runs
-- the method.  Readers of the member take it with rawget(self, 'ImageDataHash').
-- Inputs: 0) digest object (ExifTool.DigestMD5 or ExifTool.DigestSHA)
-- Returns: the object to store in self.ImageDataHash
HashMember = {
    __index = {
        add = function(member, ...) member.digest:add(...) return member end,
        digest = function(member) return member.digest:digest() end,
        hexdigest = function(member) return member.digest:hexdigest() end,
    },
    __call = function(_member, self, ...) return ExifTool.ImageDataHash(self, ...) end,
}
function ExifTool.ImageDataHashMember(digest)
    return setmetatable({ digest = digest }, HashMember)
end

-- zlib: the port's counterpart of upstream's Compress::Zlib, and of
-- IO::Compress::RawDeflate, IO::Uncompress::RawInflate and
-- IO::Uncompress::Gunzip, which run over the same zlib -- the rock
-- compress.zlib, a required dependency.  hasZlib() stands for upstream's
-- `eval { require Compress::Zlib }` checks (e.g. PDF.pm's FlateDecode
-- filter, Google.pm's ProcessHDRP gunzip), which keep their structure and
-- their "Install ..." warnings at the call sites; the check always
-- succeeds (a missing module fails in require, like any other required
-- module).  Data may be a string or a carray (read in place); results are
-- strings unless a carray is given to append the output to.
function ExifTool.hasZlib(_self)
    require('compress.zlib')
    return true
end

-- Inflate zlib-format (RFC 1950, with header) compressed data -- the
-- Compress::Zlib::inflateInit()->inflate() sequence upstream modules use
-- for e.g. PDF FlateDecode streams, with the check of its status for
-- Z_STREAM_END: data after the end of the stream is ignored, as inflate()
-- stops there. Returns (decompressed, true) on success, or (nil, false) if
-- s isn't a complete zlib-compressed stream.
function ExifTool.inflate(_self, s)
    local zlib = require('compress.zlib')
    local ok, out = pcall(zlib.decompress, s, { allowtrailing = true })
    if not ok then return nil, false end
    return out, true
end

-- Compress::Zlib status codes and window size, as upstream spells them
-- (`Compress::Zlib::Z_OK()`, `Z_STREAM_END()`, `MAX_WBITS()`).
ExifTool.Z_OK = 0
ExifTool.Z_STREAM_END = 1
ExifTool.Z_DATA_ERROR = -3
ExifTool.MAX_WBITS = 15

-- Compress::Zlib::inflateInit(-WindowBits => $wbits) equivalent: an inflate
-- stream object for upstream callers that feed compressed data piece by
-- piece (Flash.pm ReadCompressed, DICOM.pm's deflated transfer syntax).
-- Its inflate($data) returns ($out, $status) like Compress::Zlib's: Z_OK
-- while more input is needed, Z_STREAM_END once the stream is complete (and
-- on every later call, with no output), zlib's error status (Z_DATA_ERROR,
-- ...) with no output for corrupt data (and from then on).  Unlike
-- Compress::Zlib, the input argument is not consumed in place -- no
-- upstream caller of this object reads it back.
-- Inputs: 0) optional { WindowBits = N } (default MAX_WBITS = zlib header;
--         negative = raw deflate without header)
-- Returns: inflate object, or nil if the stream can't be initialized
function ExifTool.inflateInit(opts)
    local zlib = require('compress.zlib')
    local wbits = opts and opts.WindowBits or ExifTool.MAX_WBITS
    local ok, stream = pcall(zlib.decompressor, { windowBits = wbits })
    if not ok then return nil end
    return {
        inflate = function(_self, s)
            local out, status = stream:inflate(s)
            if status ~= ExifTool.Z_OK and status ~= ExifTool.Z_STREAM_END then
                return nil, status
            end
            return out, status
        end,
    }
end

-- Deflate to zlib format (RFC 1950, with header) -- the
-- Compress::Zlib::deflateInit()->deflate()/flush() sequence in one call
-- (MIE.pm, WriteQuickTime.pl), with deflateInit's MAX_MEM_LEVEL, so the
-- output is byte for byte upstream's (with the same zlib version).
-- Returns (compressed, true), or (nil, false).
function ExifTool.deflate(_self, s)
    local zlib = require('compress.zlib')
    local ok, out = pcall(zlib.compress, s, { memLevel = zlib.MAX_MEM_LEVEL })
    if not ok then return nil, false end
    return out, true
end

-- Compress::Zlib::deflateInit() equivalent: a deflate stream object whose
-- deflate($data) returns the compressed output so far (undef on error) and
-- flush() the rest (e.g. WritePNG.pl's iCCP/zTXt/iTXt chunks, which feed
-- the data and flush separately).  deflateInit's parameters: default
-- level, MAX_WBITS, MAX_MEM_LEVEL (zlib's own default memLevel is 8), so
-- the output is byte for byte upstream's.  Both methods take an optional
-- carray as last argument, to which the output is appended (and which is
-- then returned).
function ExifTool.deflateInit()
    local zlib = require('compress.zlib')
    local ok, stream = pcall(zlib.compressor, { memLevel = zlib.MAX_MEM_LEVEL })
    if not ok then return nil end
    return {
        deflate = function(_self, s, out)
            local ok2, res = pcall(stream.update, stream, s, out)
            if not ok2 then return nil end
            return res or ''    -- (no output yet: '', as Compress::Zlib)
        end,
        -- (upstream appends flush() to the deflate() output, where an undef
        --  appends nothing: '' on error here, or the carray unchanged)
        flush = function(_self, out)
            local ok2, res = pcall(stream.finish, stream, nil, out)
            if not ok2 then return out or '' end
            return res
        end,
    }
end

-- Inflate RAW-deflate (RFC 1951, no header) compressed data -- the
-- IO::Uncompress::RawInflate equivalent (e.g. FLIF.pm's metadata chunks).
-- Data after the end of the stream is ignored, as by inflate above.
function ExifTool.inflateRaw(_self, s)
    local zlib = require('compress.zlib')
    local ok, out = pcall(zlib.decompress, s, { format = 'raw', allowtrailing = true })
    if not ok then return nil, false end
    return out, true
end

-- IO::Uncompress::RawInflate::rawinflate(\$in => \$out) equivalent, with
-- that function's defaults (Transparent => 1, BlockSize => 16384, no
-- MultiStream): the first block of input decides whether the data is raw
-- deflate at all -- if it fails to inflate, or the input ends there without
-- completing the stream, the input is passed through unchanged (and the
-- call succeeds); a failure after the first block is an error.  Data after
-- the end of the stream is ignored.
-- Returns (output, true) on success, or (nil, false) on error.
function ExifTool.rawinflate(_self, s)
    local zlib = require('compress.zlib')
    local blockSize = 16384
    local ok, stream = pcall(zlib.decompressor, { format = 'raw' })
    if not ok then return nil, false end
    local out, status = stream:inflate(s:sub(1, blockSize))
    if (status ~= ExifTool.Z_OK and status ~= ExifTool.Z_STREAM_END) or
       (status ~= ExifTool.Z_STREAM_END and #s <= blockSize)
    then
        return s, true      -- not raw deflate data: read it transparently
    end
    if status == ExifTool.Z_STREAM_END then return out, true end
    local out2, status2 = stream:inflate(s:sub(blockSize + 1))
    if status2 ~= ExifTool.Z_STREAM_END then return nil, false end
    return out .. out2, true
end

-- Deflate to RAW deflate (RFC 1951, no header) -- the
-- IO::Compress::RawDeflate::rawdeflate equivalent (e.g. FLIF.pm's metadata
-- chunks), with its parameters: Z_DEFAULT_COMPRESSION and, from
-- Compress::Raw::Zlib, MAX_MEM_LEVEL, so the output is byte for byte what
-- upstream writes (with the same zlib version).
function ExifTool.deflateRaw(_self, s)
    local zlib = require('compress.zlib')
    local ok, out = pcall(zlib.compress, s, { format = 'raw', memLevel = zlib.MAX_MEM_LEVEL })
    if not ok then return nil, false end
    return out, true
end

-- zlib's messages for its status codes, as Compress::Raw::Zlib spells them
-- in an "Inflation Error: ..." (zError()).
zlibErrMsg = {
    [2] = 'need dictionary',
    [-1] = 'file error',
    [-2] = 'stream error',
    [-3] = 'data error',
    [-4] = 'insufficient memory',
    [-5] = 'buffer error',
    [-6] = 'incompatible version',
}

-- IO::Uncompress::Gunzip::gunzip(\$in => \$out) equivalent (Google.pm's
-- ProcessHDRP), with that function's defaults: Transparent => 1 (input
-- without the gzip magic number is passed through unchanged, and the call
-- succeeds), Strict => 0 (the CRC and length in the trailer are not
-- checked, a missing trailer is no error), no MultiStream (data after the
-- end of the first deflate stream is ignored).  Only the gzip header is
-- recognized (zlib-format data is passed through, as upstream does).
-- Returns the decompressed string, or (nil, message) with the text of
-- $IO::Uncompress::Gunzip::GunzipError.
function ExifTool.gunzip(_self, s)
    local zlib = require('compress.zlib')
    if s:sub(1, 2) ~= '\x1f\x8b' then return s end    -- (Transparent)
    if #s < 10 then return nil, 'Header Error: Minimum header size is 10 bytes' end
    local cm, flag = s:byte(3, 4)
    if cm ~= 8 then return nil, 'Header Error: Not Deflate (CM is ' .. cm .. ')' end
    if flag & 0xe0 ~= 0 then return nil, 'Header Error: Use of Reserved Bits in FLG field.' end
    local pos = 11
    if flag & 0x04 ~= 0 then                -- FEXTRA
        if #s < pos + 1 then return nil, 'Header Error: Truncated in FEXTRA Length Section' end
        local xlen = s:byte(pos) + s:byte(pos + 1) * 256
        pos = pos + 2
        if #s < pos + xlen - 1 then return nil, 'Header Error: Truncated in FEXTRA Body Section' end
        pos = pos + xlen
    end
    if flag & 0x08 ~= 0 then                -- FNAME
        local z = s:find('\0', pos, true)
        if not z then return nil, 'Header Error: Truncated in FNAME Section' end
        pos = z + 1
    end
    if flag & 0x10 ~= 0 then                -- FCOMMENT
        local z = s:find('\0', pos, true)
        if not z then return nil, 'Header Error: Truncated in FCOMMENT Section' end
        pos = z + 1
    end
    if flag & 0x02 ~= 0 then                -- FHCRC
        if #s < pos + 1 then return nil, 'Header Error: Truncated in FHCRC Section' end
        pos = pos + 2
    end
    local ok, stream = pcall(zlib.decompressor, { format = 'raw' })
    if not ok then return nil, 'Inflation Error: ' .. zlibErrMsg[-2] end
    local out, status = stream:inflate(s:sub(pos))
    if status == ExifTool.Z_STREAM_END then return out end
    if status == ExifTool.Z_OK or status == -5 then
        return nil, 'unexpected end of file'
    end
    return nil, 'Inflation Error: ' .. (zlibErrMsg[status] or '')
end

--------------------------------------------------------------------------------
-- Identify trailer ending at specified offset from end of file
-- Inputs: 0) RAF reference, 1) offset from end of file (0 by default)
-- Returns: Trailer info hash (with RAF and DirName set),
--          or undef if no recognized trailer was found
-- Notes: leaves file position unchanged
function ExifTool:IdentifyTrailer(raf, offset)
    if not perlTruthy(offset) then offset = 0 end
    local pos = raf:Tell()
    local buff, type_, len
    while raf:Seek(-offset, 2) do -- luacheck: ignore 512 (upstream `while (...) { ...; last; }`)
        len = raf:Tell()
        if len <= 0 then break end
        -- read up to 64 bytes before specified offset from end of file
        if len > 64 then len = 64 end
        local n
        if raf:Seek(-len, 1) then n, buff = raf:Read(len) end
        if n ~= len then break end
        if perl.isMatch(buff, [[(?s)AXS(!|\*).{8}$]]) then
            type_ = 'AFCP'
        elseif perl.isMatch(buff, [[\xa1\xb2\xc3\xd4$]]) then
            type_ = 'FotoStation'
        elseif perl.isMatch(buff, [[cbipcbbl$]]) then
            type_ = 'PhotoMechanic'
        elseif perl.isMatch(buff, [[^CANON OPTIONAL DATA\0]]) then
            type_ = 'CanonVRD'
        elseif perl.isMatch(buff, [[(?s)~\0\x04\0zmie~\0\0\x06.{4}[\x10\x18]\x04$]]) or
               perl.isMatch(buff, [[(?s)~\0\x04\0zmie~\0\0\x0a.{8}[\x10\x18]\x08$]])
        then
            type_ = 'MIE'
        elseif perl.isMatch(buff, [[\0\0(QDIOBS|SEFT)$]]) then
            type_ = 'Samsung'
        elseif perl.isMatch(buff, [[(?s)8db42d694ccc418790edff439fe026bf$]]) then
            type_ = 'Insta360'
        elseif perl.isMatch(buff, [[\0{6}/NIKON APP$]]) then
            type_ = 'NikonApp'
        elseif perl.isMatch(buff, [[\xff{4}\x1b\*9HWfu\x84\x93\xa2\xb1$]]) then
            type_ = 'Vivo'
        elseif perl.isMatch(buff, [[(?s)jxrs...\0$]]) then
            type_ = 'OnePlus'
        elseif perlTruthy(self.ProcessGoogleTrailer) then
            -- check for Google trailer information if specific XMP tags exist
            type_ = 'Google'
        end
        break
    end
    raf:Seek(pos, 0)    -- restore original file position
    if type_ then return { RAF = raf, DirName = type_ } end
    return nil
end

--------------------------------------------------------------------------------
-- Read/rewrite trailer information (including multiple trailers)
-- Inputs: 0) ExifTool object ref, 1) DirInfo ref:
-- - requires RAF and DirName
-- - OutFile is a scalar reference for writing
-- - scans from current file position for each trailer if ScanForTrailer is set
--   (current file position is just after JPEG EOF for a JPEG image)
-- Returns: 1 if trailer was processed or couldn't be processed (or written OK)
--          0 if trailer was recognized but offsets need fixing (or write error)
-- - DirName, DirLen, DataPos, Offset, Fixup and OutFile are updated
-- - preserves current file position and byte order
function ExifTool:ProcessTrailers(dirInfo)
    local dirName = dirInfo.DirName
    local outfile = dirInfo.OutFile
    local offset = dirInfo.Offset or 0
    local fixup = dirInfo.Fixup
    local raf = dirInfo.RAF
    local pos = raf:Tell()
    local byteOrder = ExifTool.GetByteOrder()
    local success = 1
    local path = self.PATH

    -- get position of end of file
    raf:Seek(0,2)
    self.FileEnd = raf:Tell()

    while true do -- loop through all trailers
        raf:Seek(pos)
        -- (outBuff is the box \$outBuff; its value is Perl's $outBuff)
        local proc, outBuff
        -- trailer-processing procs residing in modules of a different name
        local module = ({
            Insta360 = 'QuickTimeStream.pl',
            NikonApp = 'Nikon.pm',
            Vivo     = 'Trailer.pm',
            OnePlus  = 'Trailer.pm',
            Google   = 'Trailer.pm',
        })[dirName] or dirName .. '.pm'
        require('lexiftool.' .. perl.subst(module, [[\..*]], ''))  -- (require "Image/ExifTool/$module")
        module = perl.subst(module, [[(Stream)?\..*]], '')   -- remove extension and change QuickTimeStream to QuickTime
        -- (package Image::ExifTool::$module is the Lua module lexiftool.$module)
        proc = require('lexiftool.' .. module)['Process' .. dirName]
        if outfile then
            -- write to local buffer so we can add trailer in proper order later
            if perlTruthy(outfile.value) then outBuff = { value = carray.new('char') }; dirInfo.OutFile = outBuff end
            -- must generate new fixup if necessary so we can shift
            -- the old fixup separately after we prepend this trailer
            dirInfo.Fixup = nil
        end
        dirInfo.DirLen = nil        -- reset trailer length
        dirInfo.Offset = offset     -- set offset from end of file
        dirInfo.Trailer = 1         -- set Trailer flag in case proc cares
        -- add trailer and DirName to SubDirectory PATH
        path[#path + 1] = 'Trailer'
        path[#path + 1] = dirName
--
-- Call proc to read or write this trailer
--
-- Proc inputs:
--   0) ExifTool ref, with FileEnd set, and TrailerStart possibly set (start of all trailers)
--   1) DirInfo with the following elements:
--        DirName - name of this trailer
--        RAF     - RAF reference
--        Offset  - positive offset from end of this trailer to the end of file
--        OutFile - (write mode) scalar reference for output buffer consisting of an empty string
--        Trailer - flag set so proc knows we are processing a trailer (if it cares)
--        Fixup   - optional fixup for pointers in trailer
--        ScanForTrailer - set if we should now scan for the trailer start.  For JPEG
--           images the ExifTool TrailerStart member will also be set, but for TIFF
--           images TrailerStart will only be set when writing, so the proc should
--           scan from the current file position when reading in a TIFF image.
-- Proc returns in read mode (OutFile not set):
--   1 = success
--   0 = error processing trailer (no warning will be issued and remaining trailers will be ignored)
--  -1 = must scan from TrailerStart since length can not be determined
--       (in which case this routine will be called again later when TrailerStart is known)
-- Proc returns in write mode:
--   1 = success (and proc updates OutFile with the trailer to write, or empty string to delete)
--   0 = error processing trailer (will issue minor error)
--  -1 = caller to copy or delete the trailer as-is (from TrailerStart if DataPos isn't set)
--   - TrailerStart will always be set in write mode
--   - the write routine will not be called if all trailers are being deleted
-- Proc sets the following elements of $dirInfo in both read and write mode:
--   DataPos - file position for start of this trailer
--   DirLen  - length of this trailer (subsequent trailers are not processed if this is not set)
--   Fixup   - for any pointers in the trailer that need adjusting
--
        local result = proc(self, dirInfo)

        -- restore PATH (pop last 2 items)
        path[#path] = nil
        path[#path] = nil

        local dataPos, dirLen = dirInfo.DataPos, dirInfo.DirLen
        if outfile then
            if result < 0 then
                -- copy or delete the trailer ourself
                result = 1
                if perlTruthy(self.TrailerStart) then
                    if not perlTruthy(dataPos) then dataPos = self.TrailerStart end
                    if not perlTruthy(dirLen) then dirLen = self.FileEnd - offset - dataPos end
                end
                if self.DEL_GROUP.Trailer or self.DEL_GROUP[dirName] then
                    local bytes = perlTruthy(dirLen) and ' (' .. dirLen .. ' bytes)' or ''
                    self:VPrint(0, 'Deleting ' .. dirName .. ' trailer' .. bytes .. "\n")
                    self.CHANGED = (self.CHANGED or 0) + 1
                elseif perlTruthy(dataPos) and perlTruthy(dirLen) then
                    self:VPrint(0, 'Copying ' .. dirName .. ' trailer (' .. dirLen .. " bytes)\n")
                    -- (Read into ${$$dirInfo{OutFile}}: the box takes the bytes read)
                    local n, buff
                    if raf:Seek(dataPos) then
                        n, buff = raf:Read(dirLen)
                        dirInfo.OutFile.value = carray.new('char'):append(buff)
                    end
                    if n ~= dirLen then result = 0 end
                else
                    result = 0
                end
            end
            if result > 0 then
                if outBuff and perlTruthy(outBuff.value) then
                    -- write trailers to OutFile in original order
                    outfile.value = carray.new('char'):append(outBuff.value, outfile.value)
                    -- must adjust old fixup start if it exists
                    if fixup then fixup.Start = fixup.Start + perl.length(outBuff.value) end
                    outBuff.value = carray.new('char')  -- free memory
                end
                if dirInfo.Fixup then
                    if fixup then
                        -- add fixup for subsequent trailers to the fixup for this trailer
                        -- (but first we must adjust for the new start position)
                        fixup.Shift = fixup.Shift + dirInfo.Fixup.Start
                        fixup.Start = fixup.Start - dirInfo.Fixup.Start
                        dirInfo.Fixup:AddFixup(fixup)
                    end
                    fixup = dirInfo.Fixup   -- save fixup
                end
            else
                if perlTruthy(self:Error('Error rewriting ' .. dirName .. ' trailer', 2)) then success = 0 end
                break
            end
        elseif result < 0 then
            -- can't continue if we must scan for this trailer
            success = 0
            break
        end
        if not (result > 0 and perlTruthy(dirLen)) then break end
        offset = offset + dirLen
        if perlTruthy(dataPos) and perlTruthy(self.TrailerStart) and dataPos <= self.TrailerStart then break end
        -- look for next trailer
        local nextTrail = self:IdentifyTrailer(raf, offset)
        -- process Google trailer after all others if necessary and not done already
        if not nextTrail then
            if not perlTruthy(self.ProcessGoogleTrailer) then break end
            nextTrail = { DirName = 'Google', RAF = raf }
        end
        dirName = nextTrail.DirName
        dirInfo.DirName = dirName
    end
    ExifTool.SetByteOrder(byteOrder)    -- restore original byte order
    raf:Seek(pos)                       -- restore original file position
    dirInfo.OutFile = outfile           -- restore original outfile
    dirInfo.Offset = offset             -- return offset from EOF to start of first trailer
    dirInfo.Fixup = fixup               -- return fixup information
    return success
end

--------------------------------------------------------------------------------
-- JPEG constants

-- JPEG marker names
-- (published like upstream's package hash %Image::ExifTool::jpegMarker,
--  because Jpeg2000.lua's ProcessJP2 mixes in its %j2cMarker names)
ExifTool.jpegMarker = {
    [0x00] = 'NULL',
    [0x01] = 'TEM',
    [0xc0] = 'SOF0', -- to SOF15, with a few exceptions below
    [0xc4] = 'DHT',
    [0xc8] = 'JPGA',
    [0xcc] = 'DAC',
    [0xd0] = 'RST0', -- to RST7
    [0xd8] = 'SOI',
    [0xd9] = 'EOI',
    [0xda] = 'SOS',
    [0xdb] = 'DQT',
    [0xdc] = 'DNL',
    [0xdd] = 'DRI',
    [0xde] = 'DHP',
    [0xdf] = 'EXP',
    [0xe0] = 'APP0', -- to APP15
    [0xf0] = 'JPG0',
    [0xfe] = 'COM',
}
local jpegMarker = ExifTool.jpegMarker

-- lookup for size of JPEG marker length word
-- (2 bytes assumed unless specified here)
markerLenBytes = {
    [0x00] = 0,  [0x01] = 0,
    [0xd0] = 0,  [0xd1] = 0,  [0xd2] = 0,  [0xd3] = 0,  [0xd4] = 0,  [0xd5] = 0,  [0xd6] = 0,  [0xd7] = 0,
    [0xd8] = 0,  [0xd9] = 0,  [0xda] = 0,
    -- J2C
    [0x30] = 0,  [0x31] = 0,  [0x32] = 0,  [0x33] = 0,  [0x34] = 0,  [0x35] = 0,  [0x36] = 0,  [0x37] = 0,
    [0x38] = 0,  [0x39] = 0,  [0x3a] = 0,  [0x3b] = 0,  [0x3c] = 0,  [0x3d] = 0,  [0x3e] = 0,  [0x3f] = 0,
    [0x4f] = 0,
    [0x92] = 0,  [0x93] = 0,
    -- J2C extensions
    [0x74] = 4, [0x75] = 4, [0x77] = 4,
}

--------------------------------------------------------------------------------
-- Get JPEG marker name
-- Inputs: 0) Jpeg number
-- Returns: marker name
function ExifTool.JpegMarkerName(marker)
    local markerName = jpegMarker[marker]
    if not markerName then
        markerName = jpegMarker[marker & 0xf0]
        local prefix = markerName and markerName:match('^([A-Z]+)%d+$')
        if prefix then
            markerName = prefix .. (marker & 0x0f)
        else
            markerName = sprintf('marker 0x%.2x', marker)
        end
    end
    return markerName
end

--------------------------------------------------------------------------------
-- Adjust directory start position
-- Inputs: 0) dirInfo ref, 1) start offset
--         2) Base for offsets (relative to DataPos, defaults to absolute Base of 0)
function ExifTool.DirStart(dirInfo, start, base)
    dirInfo.DirStart = start
    dirInfo.DirLen = dirInfo.DirLen - start
    if base ~= nil then
        dirInfo.Base = dirInfo.DataPos + base
        dirInfo.DataPos = -base    -- (relative to Base!)
    end
end
local DirStart = ExifTool.DirStart

-- Highest index of a Perl array that is kept here as a Lua table with 0-based
-- keys and holes (Perl's `$#array`, -1 when empty) -- the chunk lists below
-- are such arrays, filled by chunk number
function lastIndex(array)
    local last = -1
    for i in pairs(array) do
        if type(i) == 'number' and i > last then last = i end
    end
    return last
end

--------------------------------------------------------------------------------
-- Extract metadata from a jpg image
-- Inputs: 0) ExifTool object reference, 1) dirInfo ref with RAF set
--         2) tag table ref to process JPEG-like metadata
-- Returns: 1 on success, 0 if this wasn't a valid JPEG file
-- (Perl keeps the parameter $dirInfo and the per-segment hash %dirInfo apart
--  by sigil; here both are `dirInfo`, the hash shadowing the parameter after
--  its last use, so the shadowing warning is silenced for this function)
-- luacheck: push ignore 42
function ExifTool:ProcessJPEG(dirInfo, optionalTagTable)
    local options = self.OPTIONS
    local verbose = options.Verbose
    local out = options.TextOut or io.stdout
    local fast = perlTruthy(options.FastScan) and options.FastScan or 0
    local raf = dirInfo.RAF
    local req = self.REQ_TAG_LOOKUP or {}
    local htmlDump = self.HTML_DUMP
    local dumpParms = { Out = out, Prefix = self.INDENT }
    local ch, s, length, hash, hashsize, indent
    local xmth = {}
    local success, wantTrailer, trailInfo, foundSOS, gotSize, jumbfChunk = nil, nil, nil, nil, nil, {}
    local iccChunk, iccChunkCount, iccChunksTotal, flirChunk, flirCount, flirTotal = {}, nil, nil, {}, nil, nil
    local preview, scalado, dqt, subSampling, dumpEnd, extendedXMP = nil, nil, {}, nil, nil, {}

    indent = (self.INDENT:gsub('  $', ''))
    if not raf then
        raf = RandomAccess:new(dirInfo.DataPt)
        local start = dirInfo.DirStart or 0
        if start ~= 0 then raf:Seek(start, 0) end
        self:VerboseDir('JPEG', nil, #dirInfo.DataPt - start)
    end
    -- get pointer to hash object if it exists and we are the top-level JPEG or JP2
    -- (rawget: ExifTool.ImageDataHash is also the name of the method)
    if perl.matches(self.FILE_TYPE, [[^(JPEG|JP2)$]]) and not perlTruthy(self.DOC_NUM) then
        hash = rawget(self, 'ImageDataHash')
        hashsize = 0
    end
    -- check to be sure this is a valid JPG (or J2C, or EXV) file
    local n
    n, s = raf:Read(2)
    if n == 2 and perl.matches(s, [=[^\xff[\xd8\x4f\x01]]=]) then
        optionalTagTable = nil
    elseif optionalTagTable then
        if perl.matches(s, [=[^\xff[\xe0-\xef]]=]) then
            if not raf:Seek(-2, 1) then self:Error('Seek error') return 1 end
        else
            -- (upstream's elsif reads the next 2 bytes inside its condition)
            local xiaomi = dirInfo.XiaomiMess and s == '\0\0'
            if xiaomi then n, s = raf:Read(2); xiaomi = (n == 2 and s == '\0\x0a') end
            if xiaomi then
                optionalTagTable = nil      -- (standard JPEG APP segments)
            else
                return 0
            end
        end
    end
    if s == '\255\1' then
        n, s = raf:Read(5)
        if not (n == 5 and s == 'Exiv2') then return 0 end
        self.FILE_TYPE = 'EXV'
    end
    local appBytes = 0
    local calcImageLen = req.jpegimagelength
    if perlTruthy(options.RequestAll) and perl.num(options.RequestAll) > 2 then
        calcImageLen = 1
    end
    if not self.VALUE.FileType or (perlTruthy(self.DOC_NUM) and perlTruthy(options.ExtractEmbedded)) then
        self:SetFileType()                  -- set FileType tag
        if perl.num(fast) > 2 then return 1 end       -- don't process file when FastScan > 2
        self.LOW_PRIORITY_DIR.IFD1 = 1      -- lower priority of IFD1 tags
    end
    if perlTruthy(self:Options('FastScan')) then raf.NoBuffer = 1 end -- disable buffering in FastScan mode

    if perl.num(verbose) < 4 then dumpParms.MaxLen = 128 end
    if htmlDump and not optionalTagTable then
        dumpEnd = raf:Tell()
        local t, m
        if s == 'Exiv2' then n, t, m = 7, 'EXV', 'TEM' else n, t, m = 2, 'JPEG', 'SOI' end
        local pos = dumpEnd - n
        if pos ~= 0 then self:HDump(0, pos, '[unknown header]') end
        self:HDump(pos, n, t .. ' header', m .. ' Marker')
    end
    local path = self.PATH
    local pn = #path

    -- (upstream sets the input record separator $/ to 0xff (the JPEG marker)
    --  to make reading quicker; here it is passed to each ReadLine call)

    local nextMarker, nextSegDataPt, nextSegPos, combinedSegData, firstSegPos, skipData
    skipData = {}

    -- read file until we reach an end of image (EOI) or start of scan (SOS)
    while true do
        -- set marker and data pointer for current segment
        local marker = nextMarker
        if marker and marker < 0 then break end
        local segDataPt = nextSegDataPt
        local segPos = nextSegPos
        local skipped
        nextMarker = nil
        nextSegDataPt = nil
--
-- read ahead to the next segment unless we have reached EOI, SOS or SOD
--
        if not (marker and (marker == 0xd9 or (marker == 0xda and not wantTrailer and not hash) or
            marker == 0x93))
        then
            -- (upstream's `until` loop always leaves its body via last/next,
            --  so it runs at most once)
            repeat
                -- read up to next marker (JPEG markers begin with 0xff)
                local buff
                n, buff = raf:ReadLine('\255')
                if n == 0 then
                    if not (marker ~= nil and (optionalTagTable or dirInfo.XiaomiMess)) then goto lastMarker end
                    nextMarker = -1
                    success = 1
                    break
                end
                skipped = #buff - 1
                -- JPEG markers can be padded with unlimited 0xff's
                while true do
                    n, ch = raf:Read(1)
                    if n == 0 then
                        if not dirInfo.XiaomiMess then goto lastMarker end
                        nextMarker = -1
                        markerLenBytes[nextMarker] = 0
                        success = 1
                        break
                    else
                        nextMarker = perl.ord(ch)
                        if nextMarker ~= 0xff then break end
                        skipped = skipped + 1
                    end
                end
                -- ignore any extra junk between segments in the Xiaomi mess
                if skipped ~= 0 and dirInfo.XiaomiMess and (nextMarker == 0 or
                    nextMarker == -1 or marker ~= nil and marker == 0)
                then
                    skipped = 0
                end
                -- read segment data if it exists
                if markerLenBytes[nextMarker] == nil then
                    -- read record length word
                    n, s = raf:Read(2)
                    if n ~= 2 then goto lastMarker end
                    local len = unpack_('n', s)     -- get data length
                    if not (len ~= nil and len >= 2) then goto lastMarker end
                    nextSegPos = raf:Tell()
                    len = len - 2   -- subtract size of length word
                    n, buff = raf:Read(len)
                    if n ~= len then goto lastMarker end
                    nextSegDataPt = buff    -- set pointer to our next data
                elseif markerLenBytes[nextMarker] == 4 then
                    -- handle J2C extensions with 4-byte length word
                    n, s = raf:Read(4)
                    if n ~= 4 then goto lastMarker end
                    local len = unpack_('N', s)     -- get data length
                    if not (len ~= nil and len >= 4) then goto lastMarker end
                    nextSegPos = raf:Tell()
                    len = len - 4   -- subtract size of length word
                    if not raf:Seek(len, 1) then goto lastMarker end
                elseif hash and marker ~= nil and (marker == 0x00 or marker == 0xda or
                    (marker >= 0xd0 and marker <= 0xd7))
                then
                    -- calculate hash for image data (includes leading ff d9 but not trailing ff da)
                    hash:add('\255' .. perl.chr(marker))
                    local nx = skipped - (#buff - 1)    -- number of extra 0xff's
                    if nx == 0 then
                        buff = substr(buff, 0, -1)      -- remove trailing 0xff
                    elseif nx > 1 then
                        buff = buff .. string.rep('\255', nx - 1)   -- add back extra 0xff's
                    end
                    hash:add(buff)
                    hashsize = hashsize + skipped + 2
                end
                -- read second segment too if this was the first
                if marker == nil then goto nextMarker end
            until true
        end
        do
            -- set some useful variables for the current segment
            local markerName = ExifTool.JpegMarkerName(marker)
            path[pn + 1] = markerName
            -- issue warning if we skipped some garbage
            if perlTruthy(skipped) and not foundSOS and markerName ~= 'SOS' then
                self:Warn('Skipped unknown ' .. skipped .. ' bytes after JPEG ' .. markerName .. ' segment', 1)
                if htmlDump then
                    self:HDump((nextSegPos or 0) - 4 - skipped, skipped, '[unknown ' .. skipped .. ' bytes]', nil, 0x08)
                    dumpEnd = (nextSegPos or 0) - 4
                end
            end
--
-- parse the current segment
--
            -- handle SOF markers: SOF0-SOF15, except DHT(0xc4), JPGA(0xc8) and DAC(0xcc)
            if (marker & 0xf0) == 0xc0 and (marker == 0xc0 or marker & 0x03 ~= 0) then
                length = #segDataPt
                if perlTruthy(verbose) then
                    print(out, indent .. 'JPEG ' .. markerName .. ' (' .. length .. ' bytes):\n')
                    if perl.num(verbose) > 2 then
                        local opts = { Addr = segPos }
                        for k, v in pairs(dumpParms) do opts[k] = v end
                        ExifTool.HexDump(segDataPt, nil, opts)
                    end
                elseif htmlDump then
                    self:HDump(segPos - 4, length + 4, '[JPEG ' .. markerName .. ']', nil, 0x08)
                    dumpEnd = segPos + length
                end
                if length < 6 or gotSize then goto nextMarker end
                gotSize = 1 -- (ignore subsequent SOF segments in probably corrupted JPEG)
                -- extract some useful information
                local p, h, w, nc = unpack_('Cn2C', segDataPt)
                local sof = ExifTool.GetTagTable('lexiftool.JPEG.SOF')
                self:HandleTag(sof, 'ImageWidth', w)
                self:HandleTag(sof, 'ImageHeight', h)
                self:HandleTag(sof, 'EncodingProcess', marker - 0xc0)
                self:HandleTag(sof, 'BitsPerSample', p)
                self:HandleTag(sof, 'ColorComponents', nc)
                if not (nc == 3 and length >= 15) then goto nextMarker end
                local hmin, hmax, vmin, vmax
                -- loop through all components to determine sampling frequency
                subSampling = ''
                for i = 0, nc - 1 do
                    local sf = ExifTool.Get8u(segDataPt, 7 + 3 * i)
                    subSampling = subSampling .. sprintf('%.2x', sf)
                    -- isolate horizontal and vertical components
                    local hf, vf = sf >> 4, sf & 0x0f
                    if i == 0 then
                        hmin, hmax = hf, hf
                        vmin, vmax = vf, vf
                    else
                        -- determine min/max frequencies
                        if hf < hmin then hmin = hf end
                        if hf > hmax then hmax = hf end
                        if vf < vmin then vmin = vf end
                        if vf > vmax then vmax = vf end
                    end
                end
                if hmin ~= 0 and vmin ~= 0 then
                    local hs, vs = hmax / hmin, vmax / vmin
                    self:HandleTag(sof, 'YCbCrSubSampling', ExifTool.NumStr(hs) .. ' ' .. ExifTool.NumStr(vs))
                end
                goto nextMarker
            elseif marker == 0xd9 then          -- EOI
                path[#path] = nil
                if perlTruthy(verbose) then print(out, indent .. 'JPEG EOI\n') end
                local pos = raf:Tell()
                if not perlTruthy(self.DOC_NUM) then self.TrailerStart = pos end
                if htmlDump and perlTruthy(dumpEnd) then
                    self:HDump(dumpEnd, pos - 2 - dumpEnd, '[JPEG Image Data]', nil, 0x08)
                    self:HDump(pos - 2, 2, 'JPEG EOI', nil)
                    dumpEnd = 0
                end
                if foundSOS or self.FILE_TYPE == 'EXV' then
                    success = 1
                elseif dirInfo.XiaomiMess then
                    success = 1
                    goto nextMarker     -- continue parsing APP segments after EOI (crazy I know!)
                else
                    self:Warn('Missing JPEG SOS')
                end
                if req.trailer then
                    -- read entire trailer into memory
                    if raf:Seek(0, 2) then
                        local len = raf:Tell() - pos
                        if len ~= 0 then
                            local buff
                            raf:Seek(pos, 0)
                            n, buff = raf:Read(len)
                            if n == len then self:FoundTag('Trailer', { ref = 'SCALAR', value = buff }) end
                            raf:Seek(pos, 0)
                        end
                    else
                        self:Warn('Error seeking in file')
                    end
                end
                -- we are here because we are looking for trailer information
                if wantTrailer then
                    local start = self.PreviewImageStart
                    if perlTruthy(start) or perlTruthy(options.ExtractEmbedded) then
                        local buff
                        -- most previews start right after the JPEG EOI, but the Olympus E-20
                        -- preview is 508 bytes into the trailer, the K-M Maxxum 7D preview is
                        -- 979 bytes in, and Sony previews can start up to 32 kB into the trailer.
                        -- (and Minolta and Sony previews can have a random first byte...)
                        local scanLen = perl.matches(self.Make, [[(?i)Sony]]) and 65536 or 1024
                        n, buff = raf:Read(scanLen)
                        if n ~= 0 then
                            local found, en
                            if perl.matches(buff, [[(?s)^.{4}ftyp]]) then
                                local val
                                if raf:Seek(0, 2) then
                                    local len = raf:Tell() - pos
                                    if perlTruthy(options.Binary) then
                                        if raf:Seek(pos, 0) then
                                            n, buff = raf:Read(len)
                                            if n == len then val = { ref = 'SCALAR', value = buff } end
                                        end
                                    else
                                        val = { ref = 'SCALAR', value = 'Binary data ' .. len .. ' bytes' }
                                    end
                                    if val then
                                        self:FoundTag('EmbeddedVideo', val)
                                    else
                                        self:Warn('Error reading trailer')
                                    end
                                else
                                    self:Warn('Error seeking to end of file')
                                end
                            else
                                found, en = perl.matches(buff, [[\xff\xd8\xff.]])
                                if not found and perl.matches(self.Make, [[(?i)(Minolta|Sony)]]) then
                                    found, en = perl.matches(buff, [[.\xd8\xff\xdb]])
                                end
                            end
                            if found then
                                -- adjust PreviewImageStart to this location
                                local actual = pos + en - 4
                                if perlTruthy(start) and start ~= actual and perl.num(verbose) > 1 then
                                    print(out, indent .. '(Fixed PreviewImage location: ' .. start .. ' -> ' .. actual .. ')\n')
                                end
                                -- update preview image offsets
                                if perlTruthy(start) then
                                    if perlTruthy(self.VALUE.PreviewImageStart) then self.VALUE.PreviewImageStart = actual end
                                    self.PreviewImageStart = actual
                                end
                                -- load preview now if we tried and failed earlier
                                if self.PreviewError and perlTruthy(self.PreviewImageLength) then
                                    if raf:Seek(actual, 0) then
                                        n, buff = raf:Read(self.PreviewImageLength)
                                        if n ~= 0 then
                                            self:FoundTag('PreviewImage', buff)
                                            self.PreviewError = nil
                                        end
                                    end
                                end
                            end
                        end
                        raf:Seek(pos, 0)
                    end
                end
                -- process trailer now or finish processing trailers
                -- and scan for AFCP if necessary
                local fromEnd = 0
                if trailInfo then
                    trailInfo.ScanForTrailer = 1   -- scan now if necessary
                    self:ProcessTrailers(trailInfo)
                    -- save offset from end of file to start of first trailer
                    fromEnd = trailInfo.Offset
                    trailInfo = nil -- luacheck: ignore 311 (dead here as upstream: EOI ends the loop)
                end
                if self.LeicaTrailer then
                    raf:Seek(0, 2)
                    self.LeicaTrailer.TrailPos = pos
                    self.LeicaTrailer.TrailLen = raf:Tell() - pos - fromEnd
                    loadModule('Panasonic').ProcessLeicaTrailer(self)
                end
                -- finally, dump remaining information in JPEG trailer
                if perlTruthy(verbose) or htmlDump then
                    local endPos = self.LeicaTrailerPos
                    if not perlTruthy(endPos) then
                        raf:Seek(0, 2)
                        endPos = raf:Tell() - fromEnd
                    end
                    if endPos > pos then
                        self:DumpUnknownTrailer({
                            RAF = raf,
                            DataPos = pos,
                            DirLen = endPos - pos
                        })
                    end
                end
                if calcImageLen then self:FoundTag('JPEGImageLength', pos - appBytes) end
                break       -- all done parsing file
            elseif marker == 0xda then          -- SOS
                path[#path] = nil
                foundSOS = 1
                -- all done with meta information unless we have a trailer
                if perlTruthy(verbose) then print(out, indent .. 'JPEG SOS\n') end
                -- process extended XMP now if it existed
                -- (must do this before trailers because XMP is required to process Google trailer)
                if next(extendedXMP) then
                    -- GUID indicated by the last main XMP segment
                    local goodGuid = self.VALUE.HasExtendedXMP or ''
                    -- GUID of the extended XMP that we will process ('2' for all)
                    local readGuid = perlTruthy(options.ExtendedXMP) and options.ExtendedXMP or 0
                    if perl.str(readGuid) == '1' then readGuid = goodGuid end
                    local guids = {}
                    for guid in pairs(extendedXMP) do guids[#guids + 1] = guid end
                    tsort(guids)
                    for _, guid in ipairs(guids) do
                        if #guid ~= 32 then goto nextGuid end  -- ignore other (internal) keys
                        do
                            local extXMP = extendedXMP[guid]
                            local off, offsets, warn = 0, {}, nil
                            -- make sure we have all chunks, and create a list of sorted offsets
                            while off < extXMP.Size do
                                if extXMP[off] == nil then break end
                                offsets[#offsets + 1] = off
                                off = off + #extXMP[off]
                            end
                            if off ~= extXMP.Size then
                                self:Warn('Incomplete extended XMP (GUID ' .. guid .. ')')
                                goto nextGuid
                            end
                            if guid == readGuid or perl.str(readGuid) == '2' then
                                if guid ~= goodGuid then warn = 'Reading non-' end
                                local buff = {}
                                -- assemble XMP all together
                                for _, o in ipairs(offsets) do buff[#buff + 1] = extXMP[o] end
                                local tagTablePtr = ExifTool.GetTagTable('lexiftool.XMP.Main')
                                local dirInfo = {
                                    DataPt      = table.concat(buff),
                                    Parent      = 'APP1',
                                    IsExtended  = 1,
                                }
                                path[pn + 1] = 'APP1'
                                self:ProcessDirectory(dirInfo, tagTablePtr)
                                path[#path] = nil
                            else
                                warn = 'Ignored '
                                if guid ~= goodGuid then warn = warn .. 'non-' end
                            end
                            if warn then self:Warn(warn .. 'standard extended XMP (GUID ' .. guid .. ')') end
                            extendedXMP[guid] = nil
                        end
                        ::nextGuid::
                    end
                end
                if not perlTruthy(fast) then
                    trailInfo = self:IdentifyTrailer(raf)
                    -- process trailer now unless we are doing verbose dump
                    if trailInfo and perl.num(verbose) < 3 and not htmlDump then
                        -- process trailers (keep trailInfo to finish processing later
                        -- only if we can't finish without scanning from JPEG EOF)
                        if perlTruthy(self:ProcessTrailers(trailInfo)) then trailInfo = nil end
                    end
                    if wantTrailer and perlTruthy(self.PreviewImageStart) then
                        -- seek ahead and validate preview image
                        local buff
                        local curPos = raf:Tell()
                        if raf:Seek(self.PreviewImageStart, 0) then
                            n, buff = raf:Read(4)
                            if n == 4 and perl.matches(buff, [=[(?s)^.\xd8\xff[\xc4\xdb\xe0-\xef]]=]) then
                                wantTrailer = nil
                            end
                        end
                        if not raf:Seek(curPos, 0) then break end
                    end
                    -- seek ahead and process Leica trailer
                    if self.LeicaTrailer then
                        loadModule('Panasonic').ProcessLeicaTrailer(self)
                        if self.LeicaTrailer then wantTrailer = 1 end
                    elseif perlTruthy(options.ExtractEmbedded) or (perlTruthy(self.VALUE.HiddenDataOffset) and
                        perlTruthy(self.VALUE.HiddenDataLength) and (perlTruthy(options.Validate) or req.hiddendata))
                    then
                        wantTrailer = 1
                    end
                    if trailInfo or wantTrailer or perl.num(verbose) > 2 or htmlDump then goto nextMarker end
                end
                -- must scan to EOI if Validate or JpegCompressionFactor used
                if perlTruthy(options.Validate) or calcImageLen or req.trailer or hash then goto nextMarker end
                -- nothing interesting to parse after start of scan (SOS)
                success = 1
                break   -- all done parsing file
            elseif marker == 0x93 then
                path[#path] = nil
                if perlTruthy(verbose) then print(out, indent .. 'JPEG SOD\n') end
                success = 1
                if hash and self.FILE_TYPE == 'JP2' then
                    local pos = raf:Tell()
                    self:ImageDataHash(raf, nil, 'SOD')
                    raf:Seek(pos, 0)
                end
                if perl.num(verbose) > 2 or htmlDump then goto nextMarker end
                break   -- all done parsing file
            elseif markerLenBytes[marker] ~= nil then
                -- handle other stand-alone markers and segments we skipped over
                if perlTruthy(verbose) and marker ~= 0 then
                    if perl.num(verbose) < 4 and (marker & 0xf8) == 0xd0 then goto nextMarker end
                    print(out, indent .. 'JPEG ' .. markerName .. '\n')
                end
                goto nextMarker
            elseif marker == 0xdb and #segDataPt ~= 0 and   -- DQT
                -- save the DQT data only if JPEGDigest has been requested
                -- (Note: since we aren't checking the API RequestAll option here, the application
                --  must use the RequestTags option to generate these tags if they have not been
                --  specifically requested.  The reason is that there is too much overhead involved
                --  in the calculation of this tag to make this worth the CPU time.)
                (req.jpegdigest or req.jpegqualityestimate
                or (perlTruthy(options.RequestAll) and perl.num(options.RequestAll) > 2))
            then
                local num = unpack_('C', segDataPt) & 0x0f   -- get table index
                if num < 4 then dqt[num] = segDataPt end     -- save for hash calculation
            end
            -- handle all other markers
            local dumpType = ''
            local desc, tip, xtra, useJpegMain
            length = #segDataPt
            if (marker & 0xf0) == 0xe0 then appBytes = appBytes + length + 4 end  -- total size of APP segments
            if perlTruthy(verbose) then
                print(out, indent .. 'JPEG ' .. markerName .. ' (' .. length .. ' bytes):\n')
                if perl.num(verbose) > 2 then
                    local extraParms = { Addr = segPos }
                    if perl.num(verbose) == 4 then extraParms.MaxLen = 128 end
                    local opts = {}
                    for k, v in pairs(dumpParms) do opts[k] = v end
                    for k, v in pairs(extraParms) do opts[k] = v end
                    ExifTool.HexDump(segDataPt, nil, opts)
                end
            end
            -- prepare dirInfo hash for processing this information
            local dirInfo = {
                Parent   = markerName,
                DataPt   = segDataPt,
                DataPos  = segPos,
                DataLen  = length,
                DirStart = 0,
                DirLen   = length,
                Base     = 0,
            }
            if marker == 0xe0 then              -- APP0 (JFIF, JFXX, CIFF, AVI1, Ocad)
                -- (Perl's $1 of the elsif chain: each match is kept here)
                local c1 = perl.matches(segDataPt, [[^JFXX\0(\x10|\x11|\x13)]])
                local c2 = perl.matches(segDataPt, [[^(AVI1|Ocad)]])
                if perl.matches(segDataPt, [[^JFIF\0]]) then
                    dumpType = 'JFIF'
                    DirStart(dirInfo, 5) -- start at byte 5
                    ExifTool.SetByteOrder('MM')
                    local tagTablePtr = ExifTool.GetTagTable('lexiftool.JFIF.Main')
                    self:ProcessDirectory(dirInfo, tagTablePtr)
                elseif c1 then
                    local tag = perl.ord(c1)
                    dumpType = 'JFXX'
                    local tagTablePtr = ExifTool.GetTagTable('lexiftool.JFIF.Extension')
                    local tagInfo = self:GetTagInfo(tagTablePtr, tag)
                    self:FoundTag(tagInfo, substr(segDataPt, 6))
                elseif perl.matches(segDataPt, [[(?s)^(II|MM).{4}HEAPJPGM]]) then
                    if perl.num(fast) > 1 then goto nextMarker end    -- skip processing for very fast
                    dumpType = 'CIFF'
                    local dirInfo = { RAF = RandomAccess:new(segDataPt) }
                    self.SET_GROUP1 = 'CIFF'
                    self.PATH[#self.PATH + 1] = 'CIFF'
                    loadModule('CanonRaw').ProcessCRW(self, dirInfo)
                    self.PATH[#self.PATH] = nil
                    self.SET_GROUP1 = nil
                elseif c2 then
                    dumpType = c2
                    ExifTool.SetByteOrder('MM')
                    local tagTablePtr = ExifTool.GetTagTable('lexiftool.JPEG.' .. dumpType)
                    DirStart(dirInfo, 4)
                    self:ProcessDirectory(dirInfo, tagTablePtr)
                end
            elseif marker == 0xe1 then          -- APP1 (EXIF, XMP, QVCI, PARROT)
                -- (some Kodak cameras don't put a second "\0", and I have seen an
                --  example where there was a second 4-byte APP1 segment header)
                local c1 = perl.matches(segDataPt, [[(?is)^(.{0,4})Exif\0.]])
                if c1 then
                    -- luacheck: ignore 311 (dumpType: dead here as upstream, the branch ends with `next`)
                    dumpType = nil      -- (will be dumped here)
                    -- this is EXIF data --
                    -- get the data block (into a common variable)
                    local hdrLen = #exifAPP1hdr
                    if #c1 ~= 0 then
                        hdrLen = hdrLen + #c1
                        self:Warn('Unknown garbage at start of EXIF segment', 1)
                    elseif not perl.matches(segDataPt, [[^Exif\0]]) then
                        self:Warn('Incorrect EXIF segment identifier', 1)
                    end
                    if htmlDump then
                        self:HDump(segPos - 4, 4, 'APP1 header', 'Data size: ' .. length .. ' bytes')
                        self:HDump(segPos, hdrLen, 'Exif header', 'APP1 data type: Exif')
                        dumpEnd = segPos + length
                    end
                    local dataPt = segDataPt
                    if combinedSegData ~= nil then
                        skipData[#skipData + 1] = { segPos - 4, segPos + hdrLen }
                        combinedSegData = combinedSegData .. substr(segDataPt, hdrLen)
                        dataPt = combinedSegData
                        segPos = firstSegPos
                    end
                    -- peek ahead to see if the next segment is extended EXIF
                    if nextMarker == marker and
                        perl.isMatchDyn(nextSegDataPt, '^' .. exifAPP1hdr .. [[(?!(MM\0\x2a|II\x2a\0))]])
                    then
                        -- initialize combined data if necessary
                        if combinedSegData == nil then
                            combinedSegData = segDataPt
                            firstSegPos = segPos
                            self:Warn('File contains multi-segment EXIF', 1)
                            self.ExtendedEXIF = 1
                        end
                        goto nextMarker
                    end
                    dirInfo.DataPt = dataPt
                    dirInfo.DataPos = segPos
                    dirInfo.DataLen = #dataPt
                    dirInfo.DirLen = #dataPt
                    DirStart(dirInfo, hdrLen, hdrLen)
                    if #skipData > 0 then self.SkipData = skipData end
                    -- extract the EXIF information (it is in standard TIFF format)
                    if not perlTruthy(self:ProcessTIFF(dirInfo)) then self:Warn('Malformed APP1 EXIF segment') end
                    -- scan for Vivo HiddenData if necessary
                    if self.Make == 'vivo' and
                        -- (stored as UserComment by some models)
                        not (self.VALUE.UserComment and perl.matches(self.VALUE.UserComment, [[^filter:]]))
                    then
                        local hidden, en = perl.matches(dataPt, [[(?s)(filter: .*?; \n)\0]])
                        if hidden then
                            if htmlDump then
                                local nh = #hidden + 1
                                self:HDump(segPos + en - nh, nh, '[Vivo HiddenData]', nil, 0x08)
                            end
                            local tbl = ExifTool.GetTagTable('lexiftool.Trailer.Vivo')
                            self:HandleTag(tbl, 'HiddenData', hidden)
                        end
                    end
                    -- avoid looking for preview unless necessary because it really slows
                    -- us down -- only look for it if we found pointer, and preview is
                    -- outside EXIF, and PreviewImage is specifically requested
                    local start = self:GetValue('PreviewImageStart', 'ValueConv')
                    local plen = self:GetValue('PreviewImageLength', 'ValueConv')
                    if not perlTruthy(start) or (not perlTruthy(plen) and self.PreviewError) then
                        start = self.PreviewImageStart
                        plen = self.PreviewImageLength
                    end
                    if perlTruthy(start) and perlTruthy(plen) and ExifTool.IsInt(start) and ExifTool.IsInt(plen) and
                        start + plen > (self.EXIF_POS or 0) + #(self.EXIF_DATA or '') and
                        (req.previewimage or
                        -- (extracted normally, so check Binary option)
                        (perlTruthy(options.Binary) and not (self.EXCL_TAG_LOOKUP and self.EXCL_TAG_LOOKUP.previewimage)))
                    then
                        self.PreviewImageStart = start
                        self.PreviewImageLength = plen
                        wantTrailer = 1
                    end
                    if #skipData > 0 then
                        skipData = {}
                        self.SkipData = nil
                    end
                    -- (upstream: `undef $$dataPt` -- when the data was combined,
                    --  this is what resets $combinedSegData)
                    combinedSegData = nil
                    goto nextMarker
                elseif perl.isMatchDyn(segDataPt, '^' .. xmpExtAPP1hdr) then
                    -- off len -- extended XMP header (75 bytes total):
                    --   0  35 bytes - signature
                    --  35  32 bytes - GUID (MD5 hash of full extended XMP data in ASCII)
                    --  67   4 bytes - total size of extended XMP data
                    --  71   4 bytes - offset for this XMP data portion
                    dumpType = 'Extended XMP'
                    if length > 75 then
                        local size, off = unpack_('x67N2', segDataPt)
                        local guid = substr(segDataPt, 35, 32)
                        if perl.matches(guid, [=[[^A-Za-z0-9]]=]) then -- (technically, should be uppercase)
                            tip = 'Invalid extended XMP GUID'
                            self:Warn(tip)
                        else
                            local extXMP = extendedXMP[guid]
                            if not extXMP then
                                extXMP = { }
                                extendedXMP[guid] = extXMP
                            elseif size ~= extXMP.Size then
                                self:Warn('Inconsistent extended XMP size')
                            end
                            extXMP.Size = size
                            extXMP[off] = substr(segDataPt, 75)
                            tip = 'Full length: ' .. size .. '\nChunk offset: ' .. off .. '\nChunk length: ' ..
                                (length - 75) .. '\nGUID: ' .. guid
                            -- (delay processing extended XMP until after reading all segments)
                        end
                    else
                        tip = 'Invalid extended XMP segment'
                        self:Warn(tip)
                    end
                elseif perl.matches(segDataPt, [[^QVCI\0]]) then
                    dumpType = 'QVCI'
                    local tagTablePtr = ExifTool.GetTagTable('lexiftool.Casio.QVCI')
                    self:ProcessDirectory(dirInfo, tagTablePtr)
                elseif perl.matches(segDataPt, [[^FLIR\0]]) and length >= 8 then
                    dumpType = 'FLIR'
                    -- must concatenate FLIR chunks (note: handle the case where
                    -- some software erroneously writes zeros for the chunk counts)
                    local chunkNum = ExifTool.Get8u(segDataPt, 6)
                    local chunksTot = ExifTool.Get8u(segDataPt, 7) + 1 -- (note the "+ 1"!)
                    if perlTruthy(verbose) then
                        print(out, sprintf(indent .. 'FLIR chunk %d of %d\n', chunkNum + 1, chunksTot))
                    end
                    if flirTotal ~= nil then
                        -- abort parsing FLIR if the total chunk count is inconsistent
                        if chunksTot ~= flirTotal then flirCount = nil end
                    else
                        flirCount = 0
                        flirTotal = chunksTot
                    end
                    if flirCount ~= nil then
                        if flirChunk[chunkNum] ~= nil then
                            self:Warn('Duplicate FLIR chunk number(s)')
                            flirChunk[chunkNum] = flirChunk[chunkNum] .. substr(segDataPt, 8)
                        else
                            flirChunk[chunkNum] = substr(segDataPt, 8)
                        end
                        -- process the FLIR information if we have all of the chunks
                        flirCount = flirCount + 1
                        if flirCount >= flirTotal then
                            local flir = ''
                            for i = 0, lastIndex(flirChunk) do
                                if flirChunk[i] ~= nil then flir = flir .. flirChunk[i] end
                            end
                            flirChunk = {}  -- free memory
                            local tagTablePtr = ExifTool.GetTagTable('lexiftool.FLIR.FFF')
                            local dirInfo = {
                                DataPt   = flir,
                                Parent   = markerName,
                                DirName  = 'FLIR',
                            }
                            self:ProcessDirectory(dirInfo, tagTablePtr)
                            flirCount = nil   -- prevent reprocessing
                        end
                    else
                        self:Warn('Invalid or extraneous FLIR chunk(s)')
                    end
                elseif perl.matches(segDataPt, [[^PARROT\0(II\x2a\0|MM\0\x2a)]]) then
                    -- (don't know if this could span multiple segments)
                    local tagTablePtr = ExifTool.GetTagTable('lexiftool.JPEG.Main')
                    self:HandleTag(tagTablePtr, 'APP1', segDataPt)
                    dumpType = 'Parrot'
                else
                    -- Hmmm.  Could be XMP, let's see
                    local processed
                    if perl.matches(segDataPt, [[^(http|XMP\0)]]) or perl.matches(segDataPt, [[<(exif:|\?xpacket)]]) then
                        dumpType = 'XMP'
                        -- also try to parse XMP with a non-standard header
                        -- (note: this non-standard XMP is ignored when writing)
                        local start = perl.matchesDyn(segDataPt, '^' .. xmpAPP1hdr) and #xmpAPP1hdr or 0
                        local tagTablePtr = ExifTool.GetTagTable('lexiftool.XMP.Main')
                        DirStart(dirInfo, start)
                        dirInfo.DirName = start ~= 0 and 'XMP' or 'XML'
                        processed = perlTruthy(self:ProcessDirectory(dirInfo, tagTablePtr))
                        if processed and start == 0 then
                            self:Warn('Non-standard header for APP1 XMP segment')
                        end
                    end
                    if perlTruthy(verbose) and not processed then
                        self:Warn('Ignored APP1 segment length ' .. length .. ' (unknown header)')
                    end
                end
            elseif marker == 0xe2 then          -- APP2 (ICC Profile, FPXR, MPF, InfiRay, URN, PreviewImage)
                local c1
                if perl.matches(segDataPt, [[^ICC_PROFILE\0]]) and length >= 14 then
                    dumpType = 'ICC_Profile'
                    -- must concatenate profile chunks (note: handle the case where
                    -- some software erroneously writes zeros for the chunk counts)
                    local chunkNum = ExifTool.Get8u(segDataPt, 12)
                    local chunksTot = ExifTool.Get8u(segDataPt, 13)
                    if perlTruthy(verbose) then
                        print(out, indent .. 'ICC_Profile chunk ' .. chunkNum .. ' of ' .. chunksTot .. '\n')
                    end
                    if iccChunksTotal ~= nil then
                        -- abort parsing ICC_Profile if the total chunk count is inconsistent
                        if chunksTot ~= iccChunksTotal then iccChunkCount = nil end
                    else
                        iccChunkCount = 0
                        iccChunksTotal = chunksTot
                        if chunksTot == 0 then self:Warn('ICC_Profile chunk count is zero') end
                    end
                    if iccChunkCount ~= nil then
                        if iccChunk[chunkNum] ~= nil then
                            self:Warn('Duplicate ICC_Profile chunk number(s)')
                            iccChunk[chunkNum] = iccChunk[chunkNum] .. substr(segDataPt, 14)
                        else
                            iccChunk[chunkNum] = substr(segDataPt, 14)
                        end
                        -- process profile if we have all of the chunks
                        iccChunkCount = iccChunkCount + 1
                        if iccChunkCount >= iccChunksTotal then
                            local icc_profile = ''
                            for i = 0, lastIndex(iccChunk) do
                                if iccChunk[i] ~= nil then icc_profile = icc_profile .. iccChunk[i] end
                            end
                            iccChunk = {}  -- free memory
                            local tagTablePtr = ExifTool.GetTagTable('lexiftool.ICC_Profile.Main')
                            local dirInfo = {
                                DataPt   = icc_profile,
                                DataPos  = segPos + 14,
                                DataLen  = #icc_profile,
                                DirStart = 0,
                                DirLen   = #icc_profile,
                                Parent   = markerName,
                            }
                            self:ProcessDirectory(dirInfo, tagTablePtr)
                            iccChunkCount = nil     -- prevent reprocessing
                        end
                    else
                        self:Warn('Invalid or extraneous ICC_Profile chunk(s)')
                    end
                elseif perl.matches(segDataPt, [[^FPXR\0]]) then
                    if perl.num(fast) > 1 then goto nextMarker end    -- skip processing for very fast
                    dumpType = 'FPXR'
                    local tagTablePtr = ExifTool.GetTagTable('lexiftool.FlashPix.Main')
                    -- set flag if this is the last FPXR segment
                    dirInfo.LastFPXR = not (nextMarker == marker and perl.matches(nextSegDataPt, [[^FPXR\0]]))
                    self:ProcessDirectory(dirInfo, tagTablePtr)
                elseif perl.matches(segDataPt, [[^MPF\0]]) then
                    dumpType = nil      -- (will be dumped here)
                    DirStart(dirInfo, 4, 4)
                    dirInfo.Multi = 1   -- the MP Attribute IFD will be MPF1
                    if htmlDump then
                        self:HDump(segPos - 4, 4, 'APP2 header', 'Data size: ' .. length .. ' bytes')
                        self:HDump(segPos, 4, 'MPF header', 'APP2 data type: MPF')
                        dumpEnd = segPos + length
                    end
                    -- extract the MPF information (it is in standard TIFF format)
                    local tagTablePtr = ExifTool.GetTagTable('lexiftool.MPF.Main')
                    self:ProcessTIFF(dirInfo, tagTablePtr)
                elseif perl.matches(segDataPt, [[(?s)^....IJPEG\0]]) then
                    dumpType = 'InfiRay Version'
                    self.HasIJPEG = 1
                    ExifTool.SetByteOrder('II')
                    local tagTablePtr = ExifTool.GetTagTable('lexiftool.InfiRay.Version')
                    self:ProcessDirectory(dirInfo, tagTablePtr)
                else
                    c1 = perl.matches(segDataPt, [=[^(|QVGA\0|BGTH)\xff\xd8\xff[\xdb\xe0\xe1]]=])
                    if c1 then
                        -- Samsung/GE/GoPro="", BenQ DC C1220/Pentacon/Polaroid="QVGA\0",
                        -- Digilife DDC-690/Rollei="BGTH"
                        dumpType = 'Preview Image'
                        preview = substr(segDataPt, #c1)
                    elseif perl.matches(segDataPt, [[^XMTH]]) then
                        -- APP2 XMTH segment in XiaomiMess of HEIC file
                        dumpType = 'Xiaomi Preview'
                        if next(xmth) then
                            combinedSegData = combinedSegData .. substr(segDataPt, 4)
                            xmth.Count = xmth.Count + 1
                        elseif perl.matches(segDataPt, [=[(?s)^XMTH.{5}\xff\xd8\xff\xe1]=]) then
                            combinedSegData = substr(segDataPt, 9)
                            -- Size includes JUNK (preview image trailer?)
                            xmth.Size, xmth.Num = unpack_('x4NC', segDataPt)
                            xmth.Count = 1
                        else
                            dumpType = 'Xiaomi Junk'
                        end
                        if next(xmth) then
                            tip = 'Segment ' .. xmth.Count .. ' of ' .. xmth.Num .. '\nTotal Size: ' .. xmth.Size
                            if xmth.Count == xmth.Num then
                                if xmth.Size ~= #combinedSegData then
                                    self:Warn('Size error reding Xiaomi Preview')
                                else
                                    self:FoundTag('PreviewImage', combinedSegData)
                                end
                                combinedSegData = nil
                                xmth = {}
                            end
                        end
                    elseif perl.matches(segDataPt, [[^urn:]]) then  -- (found in Apple HDR images)
                        dumpType = 'URN'
                        useJpegMain = 1
                    elseif perlTruthy(preview) then
                        dumpType = 'Preview Image'
                        preview = preview .. segDataPt
                    end
                end
                if perlTruthy(preview) and nextMarker ~= marker then
                    self:FoundTag('PreviewImage', preview)
                    preview = nil
                end
            elseif marker == 0xe3 then          -- APP3 (Kodak "Meta", Stim)
                if perl.matches(segDataPt, [[^(Meta|META|Exif)\0\0]]) then
                    dumpType = nil      -- (will be dumped here)
                    DirStart(dirInfo, 6, 6)
                    if htmlDump then
                        self:HDump(segPos - 4, 10, 'APP3 Meta header')
                        dumpEnd = segPos + length
                    end
                    local tagTablePtr = ExifTool.GetTagTable('lexiftool.Kodak.Meta')
                    self:ProcessTIFF(dirInfo, tagTablePtr)
                elseif perl.matches(segDataPt, [[^Stim\0]]) then
                    dumpType = nil      -- (will be dumped here)
                    DirStart(dirInfo, 6, 6)
                    if htmlDump then
                        self:HDump(segPos - 4, 4, 'APP3 header', 'Data size: ' .. length .. ' bytes')
                        self:HDump(segPos, 5, 'Stim header', 'APP3 data type: Stim')
                        dumpEnd = segPos + length
                    end
                    -- extract the Stim information (it is in standard TIFF format)
                    local tagTablePtr = ExifTool.GetTagTable('lexiftool.Stim.Main')
                    self:ProcessTIFF(dirInfo, tagTablePtr)
                elseif perl.matches(segDataPt, [[^_JPSJPS_]]) then
                    dumpType = 'JPS'
                    if self.FILE_TYPE == 'JPEG' then self:OverrideFileType('JPS') end
                    ExifTool.SetByteOrder('MM')
                    local tagTablePtr = ExifTool.GetTagTable('lexiftool.JPEG.JPS')
                    self:ProcessDirectory(dirInfo, tagTablePtr)
                elseif self.HasIJPEG or self.Make == 'DJI' then
                    dumpType = self.HasIJPEG and 'InfiRay ImagingData' or 'DJI ThermalData'
                    -- add this data to the combined data if it exists
                    local dataPt = segDataPt
                    if combinedSegData ~= nil then
                        combinedSegData = combinedSegData .. segDataPt
                        dataPt = combinedSegData
                    end
                    if nextMarker == marker then
                        if combinedSegData == nil then combinedSegData = segDataPt end
                    else
                        -- process InfiRay/DJI thermal data
                        local tagTablePtr = ExifTool.GetTagTable('lexiftool.JPEG.Main')
                        self:HandleTag(tagTablePtr, 'APP3', dataPt)
                        combinedSegData = nil
                    end
                elseif perl.matches(segDataPt, [[^\xff\xd8\xff\xdb]]) then
                    dumpType = 'PreviewImage' -- (Samsung, HP, BenQ)
                    preview = segDataPt
                end
                if perlTruthy(preview) and nextMarker ~= 0xe4 then -- this preview continues in APP4
                    self:FoundTag('PreviewImage', preview)
                    preview = nil
                end
            elseif marker == 0xe4 then          -- APP4 (InfiRay, "SCALADO", FPXR, DJI, PreviewImage)
                local c1
                if perl.matches(segDataPt, [[^SCALADO\0]]) and length >= 16 then
                    dumpType = 'SCALADO'
                    local num, idx, len = unpack_('x8n2N', segDataPt)
                    -- assume that the segments are in order and just concatinate them
                    if scalado == nil then scalado = '' end
                    scalado = scalado .. substr(segDataPt, 16)
                    if idx == num - 1 then
                        if len ~= #scalado then
                            self:Warn('Possibly corrupted APP4 SCALADO data', 1)
                        end
                        local dirInfo = {
                            Parent = markerName,
                            DataPt = scalado,
                        }
                        local tagTablePtr = ExifTool.GetTagTable('lexiftool.Scalado.Main')
                        self:ProcessDirectory(dirInfo, tagTablePtr)
                        scalado = nil
                    end
                elseif perl.matches(segDataPt, [[^Qualcomm Dual Camera Attributes]]) then
                    dumpType = 'Qualcomm Dual Camera'
                    local tagTablePtr = ExifTool.GetTagTable('lexiftool.Qualcomm.DualCamera')
                    DirStart(dirInfo, 31)
                    dirInfo.DirName = 'Qualcomm Dual Camera'
                    self:ProcessDirectory(dirInfo, tagTablePtr)
                elseif perl.matches(segDataPt, [[^FPXR\0]]) then
                    if perl.num(fast) > 1 then goto nextMarker end    -- skip processing for very fast
                    dumpType = 'FPXR'
                    local tagTablePtr = ExifTool.GetTagTable('lexiftool.FlashPix.Main')
                    -- set flag if this is the last FPXR segment
                    dirInfo.LastFPXR = not (nextMarker == marker and perl.matches(nextSegDataPt, [[^FPXR\0]]))
                    self:ProcessDirectory(dirInfo, tagTablePtr)
                elseif self.Make == 'DJI' and perl.matches(segDataPt, [[^\xaa\x55\x12\x06]]) then
                    dumpType = 'DJI ThermalParams'
                    DirStart(dirInfo, 0, 0)
                    local tagTablePtr = ExifTool.GetTagTable('lexiftool.DJI.ThermalParams')
                    self:ProcessDirectory(dirInfo, tagTablePtr)
                elseif self.Make == 'DJI' and perl.isMatch(segDataPt, [[(?s)^(.{32})?.{32}\x2c\x01\x20\0]]) then
                    c1 = perl.matches(segDataPt, [[(?s)^(.{32})?.{32}\x2c\x01\x20\0]])
                    dumpType = 'DJI ThermalParams2'
                    DirStart(dirInfo, perlTruthy(c1) and 32 or 0, 0)
                    local tagTablePtr = ExifTool.GetTagTable('lexiftool.DJI.ThermalParams2')
                    self:ProcessDirectory(dirInfo, tagTablePtr)
                elseif self.Make == 'DJI' and perl.matches(segDataPt, [[(?s)^.{32}\xaa\x55\x38\0]]) then
                    dumpType = 'DJI ThermalParams3'
                    DirStart(dirInfo, 32, 0)
                    local tagTablePtr = ExifTool.GetTagTable('lexiftool.DJI.ThermalParams3')
                    self:ProcessDirectory(dirInfo, tagTablePtr)
                elseif self.HasIJPEG and length >= 120 then
                    dumpType = 'InfiRay Factory'
                    ExifTool.SetByteOrder('II')
                    local tagTablePtr = ExifTool.GetTagTable('lexiftool.InfiRay.Factory')
                    self:ProcessDirectory(dirInfo, tagTablePtr)
                elseif perlTruthy(preview) then
                    -- continued Samsung S1060 preview from APP3
                    dumpType = 'PreviewImage'
                    preview = preview .. segDataPt
                end
                -- (also seen "QTI Debug Metadata\0" segment in some newer Samsung images)
                -- BenQ DC E1050 continues preview in APP5
                if perlTruthy(preview) and nextMarker ~= 0xe5 then
                    self:FoundTag('PreviewImage', preview)
                    preview = nil
                end
            elseif marker == 0xe5 then          -- APP5 (InfiRay, Ricoh "RMETA")
                if perl.matches(segDataPt, [[^RMETA\0]]) then
                    -- (NOTE: apparently these may span multiple segments, but I haven't seen
                    -- a sample like this, so multi-segment support hasn't yet been implemented)
                    dumpType = 'Ricoh RMETA'
                    DirStart(dirInfo, 6, 6)
                    local tagTablePtr = ExifTool.GetTagTable('lexiftool.Ricoh.RMETA')
                    self:ProcessDirectory(dirInfo, tagTablePtr)
                elseif perl.matches(segDataPt, [[^ssuniqueid\0]]) then
                    local tagTablePtr = ExifTool.GetTagTable('lexiftool.Samsung.APP5')
                    self:HandleTag(tagTablePtr, 'ssuniqueid', substr(segDataPt, 11))
                elseif self.Make == 'DJI' then
                    dumpType = 'DJI ThermalCal'
                    local tagTablePtr = ExifTool.GetTagTable('lexiftool.JPEG.Main')
                    self:HandleTag(tagTablePtr, 'APP5', segDataPt)
                elseif self.HasIJPEG and length >= 38 then
                    dumpType = 'InfiRay Picture'
                    ExifTool.SetByteOrder('II')
                    local tagTablePtr = ExifTool.GetTagTable('lexiftool.InfiRay.Picture')
                    self:ProcessDirectory(dirInfo, tagTablePtr)
                elseif perlTruthy(preview) then
                    dumpType = 'PreviewImage'
                    preview = preview .. segDataPt
                    self:FoundTag('PreviewImage', preview)
                    preview = nil
                end
            elseif marker == 0xe6 then          -- APP6 (InfiRay, Toshiba EPPIM, NITF, HP_TDHD)
                if perl.matches(segDataPt, [[^EPPIM\0]]) then
                    dumpType = nil      -- (will be dumped here)
                    DirStart(dirInfo, 6, 6)
                    if htmlDump then
                        self:HDump(segPos - 4, 10, 'APP6 EPPIM header')
                        dumpEnd = segPos + length
                    end
                    local tagTablePtr = ExifTool.GetTagTable('lexiftool.JPEG.EPPIM')
                    self:ProcessTIFF(dirInfo, tagTablePtr)
                elseif perl.matches(segDataPt, [[^NITF\0]]) then
                    dumpType = 'NITF'
                    ExifTool.SetByteOrder('MM')
                    local tagTablePtr = ExifTool.GetTagTable('lexiftool.JPEG.NITF')
                    DirStart(dirInfo, 5)
                    self:ProcessDirectory(dirInfo, tagTablePtr)
                elseif perl.matches(segDataPt, [[^TDHD\x01\0\0\0]]) and length > 12 then
                    -- HP Photosmart R837 APP6 "TDHD" segment
                    dumpType = 'TDHD'
                    local tagTablePtr = ExifTool.GetTagTable('lexiftool.HP.TDHD')
                    -- (ignore first TDHD element because size includes 12-byte tag header)
                    DirStart(dirInfo, 12)
                    self:ProcessDirectory(dirInfo, tagTablePtr)
                elseif perl.matches(segDataPt, [[^GoPro\0]]) then
                    -- GoPro segment
                    dumpType = 'GoPro'
                    local tagTablePtr = ExifTool.GetTagTable('lexiftool.GoPro.GPMF')
                    DirStart(dirInfo, 6)
                    self:ProcessDirectory(dirInfo, tagTablePtr)
                elseif perl.matches(segDataPt, [[(?s)^DTAT\0\0.\{]]) then
                    dumpType = 'DJI_DTAT'
                    local tagTablePtr = ExifTool.GetTagTable('lexiftool.JPEG.Main')
                    self:HandleTag(tagTablePtr, 'APP6', segDataPt)
                elseif self.HasIJPEG and length >= 129 then
                    dumpType = 'InfiRay MixMode'
                    ExifTool.SetByteOrder('II')
                    local tagTablePtr = ExifTool.GetTagTable('lexiftool.InfiRay.MixMode')
                    self:ProcessDirectory(dirInfo, tagTablePtr)
                end
            elseif marker == 0xe7 then          -- APP7 (InfiRay, Pentax, Huawei, Qualcomm)
                local c1, c2 = perl.matches(segDataPt, [[^(PENTAX |RICOH)\0(II|MM)]])
                if c1 then
                    -- found in K-3 and Ricoh GR_IV images (is this multi-segment??)
                    ExifTool.SetByteOrder(c2)
                    dumpType = nil -- (dump this ourself)
                    local hdrLen = #c1 + 3
                    local tagTablePtr = ExifTool.GetTagTable('lexiftool.Pentax.Main')
                    DirStart(dirInfo, hdrLen, 0)
                    dirInfo.DirName = 'Pentax APP7'
                    if htmlDump then
                        self:HDump(segPos - 4, 4, 'APP7 header', 'Data size: ' .. length .. ' bytes')
                        self:HDump(segPos, hdrLen, 'Pentax header', 'APP7 data type: Pentax')
                        dumpEnd = segPos + length
                    end
                    self:ProcessDirectory(dirInfo, tagTablePtr)
                else
                    c1 = perl.matches(segDataPt, [[^HUAWEI\0\0(II|MM)]])
                    if c1 then
                        ExifTool.SetByteOrder(c1)
                        dumpType = nil -- (dump this ourself)
                        local hdrLen = 16
                        local tagTablePtr = ExifTool.GetTagTable('lexiftool.Unknown.Main')
                        DirStart(dirInfo, hdrLen, 8)
                        dirInfo.DirName = 'Huawei APP7'
                        if htmlDump then
                            self:HDump(segPos - 4, 4, 'APP7 header', 'Data size: ' .. length .. ' bytes')
                            self:HDump(segPos, hdrLen, 'Huawei header', 'APP7 data type: Huawei')
                            dumpEnd = segPos + length
                        end
                        self.SET_GROUP0 = 'APP7'
                        self.SET_GROUP1 = 'Huawei'
                        self:ProcessDirectory(dirInfo, tagTablePtr)
                        self.SET_GROUP0 = nil
                        self.SET_GROUP1 = nil
                    elseif perl.matches(segDataPt, [[^DJI-DBG\0]]) then
                        dumpType = 'DJI Info'
                        local tagTablePtr = ExifTool.GetTagTable('lexiftool.DJI.Info')
                        DirStart(dirInfo, 8, 0)
                        self.SET_GROUP0 = 'APP7'
                        self:ProcessDirectory(dirInfo, tagTablePtr)
                        self.SET_GROUP0 = nil
                    elseif perl.matches(segDataPt, [[^\x1aQualcomm Camera Attributes]]) then
                        -- found in HP iPAQ_VoiceMessenger
                        dumpType = 'Qualcomm'
                        local tagTablePtr = ExifTool.GetTagTable('lexiftool.Qualcomm.Main')
                        DirStart(dirInfo, 27)
                        dirInfo.DirName = 'Qualcomm'
                        self:ProcessDirectory(dirInfo, tagTablePtr)
                    elseif self.HasIJPEG and length >= 32 then
                        dumpType = 'InfiRay OpMode'
                        ExifTool.SetByteOrder('II')
                        local tagTablePtr = ExifTool.GetTagTable('lexiftool.InfiRay.OpMode')
                        self:ProcessDirectory(dirInfo, tagTablePtr)
                    end
                end
            elseif marker == 0xe8 then          -- APP8 (InfiRay, SPIFF)
                -- my sample SPIFF has 32 bytes of data, but spec states 30
                if perl.matches(segDataPt, [[^SPIFF\0]]) and length == 32 then
                    dumpType = 'SPIFF'
                    DirStart(dirInfo, 6)
                    local tagTablePtr = ExifTool.GetTagTable('lexiftool.JPEG.SPIFF')
                    self:ProcessDirectory(dirInfo, tagTablePtr)
                elseif self.HasIJPEG and length >= 32 then
                    dumpType = 'InfiRay Isothermal'
                    ExifTool.SetByteOrder('II')
                    local tagTablePtr = ExifTool.GetTagTable('lexiftool.InfiRay.Isothermal')
                    self:ProcessDirectory(dirInfo, tagTablePtr)
                elseif perl.matches(segDataPt, [[^SEAL\0]]) then
                    dumpType = 'SEAL'
                    DirStart(dirInfo, 5)
                    self:ProcessDirectory(dirInfo, ExifTool.GetTagTable('lexiftool.XMP.SEAL'))
                end
            elseif marker == 0xe9 then          -- APP9 (InfiRay, Media Jukebox)
                if perl.matches(segDataPt, [[^Media Jukebox\0]]) and length > 22 then
                    dumpType = 'MediaJukebox'
                    -- (start parsing after the "<MJMD>")
                    DirStart(dirInfo, 22)
                    dirInfo.DirName = 'MediaJukebox'
                    local XMP = loadModule('XMP')
                    local tagTablePtr = ExifTool.GetTagTable('lexiftool.JPEG.MediaJukebox')
                    self:ProcessDirectory(dirInfo, tagTablePtr, XMP.ProcessXMP)
                elseif self.HasIJPEG and length >= 768 then
                    dumpType = 'InfiRay Sensor'
                    ExifTool.SetByteOrder('II')
                    local tagTablePtr = ExifTool.GetTagTable('lexiftool.InfiRay.Sensor')
                    self:ProcessDirectory(dirInfo, tagTablePtr)
                elseif perl.matches(segDataPt, [[^SEAL\0]]) then
                    dumpType = 'SEAL'
                    DirStart(dirInfo, 5)
                    self:ProcessDirectory(dirInfo, ExifTool.GetTagTable('lexiftool.XMP.SEAL'))
                end
            elseif marker == 0xea then          -- APP10 (PhotoStudio Unicode comments, HDR gain curve)
                if perl.matches(segDataPt, [[^UNICODE\0]]) then
                    dumpType = 'PhotoStudio'
                    local comment = self:Decode(substr(segDataPt, 8), 'UTF16', 'MM')
                    self:FoundTag('Comment', comment)
                elseif perl.matches(segDataPt, [[(?s)^AROT\0\0.{4}]]) then
                    dumpType = 'AROT' -- (HDR gain curve? PH guess)
                    useJpegMain = 1
                end
            elseif marker == 0xeb then          -- APP11 (JPEG-HDR, JUMBF)
                local c1
                if perl.matches(segDataPt, [[^HDR_RI ]]) then
                    dumpType = 'JPEG-HDR'
                    local dataPt = segDataPt
                    if combinedSegData ~= nil then
                        local found, en = perl.matches(segDataPt, [[~\0]])
                        if found then
                            combinedSegData = combinedSegData .. substr(segDataPt, en)
                        else
                            self:Warn('Invalid format for JPEG-HDR extended segment')
                        end
                        dataPt = combinedSegData
                    end
                    if nextMarker == marker and perl.matches(nextSegDataPt, [[^HDR_RI ]]) then
                        if combinedSegData == nil then combinedSegData = segDataPt end
                    else
                        local tagTablePtr = ExifTool.GetTagTable('lexiftool.JPEG.HDR')
                        local dirInfo = { DataPt = dataPt }
                        self:ProcessDirectory(dirInfo, tagTablePtr)
                        combinedSegData = nil
                    end
                else
                    c1 = perl.matches(segDataPt, [[(?s)^(JP..)]])
                    if c1 and #segDataPt >= 16 then
                        -- JUMBF extension marker
                        local hdr = c1  -- luacheck: ignore 211 (unused upstream too)
                        dumpType = 'JUMBF'
                        ExifTool.SetByteOrder('MM')
                        -- (sequence should start from 1, but some software incorrectly writes 0)
                        local seq = ExifTool.Get32u(segDataPt, 4)
                        local len = ExifTool.Get32u(segDataPt, 8)
                        local type = substr(segDataPt, 12, 4)
                        -- a Microsoft bug writes $len and $type incorrectly as little-endian
                        if type == 'bmuj' then
                            self:Warn('Wrong byte order in C2PA APP11 JUMBF header')
                            type = 'jumb'
                            len = unpack_('x8V', segDataPt)
                            -- fix the header
                            segDataPt = substr(segDataPt, 0, 8) .. ExifTool.Set32u(len) .. type .. substr(segDataPt, 16)
                        end
                        local hdrLen
                        if len == 1 and #segDataPt >= 24 then
                            -- (haven't seen this with the Microsoft bug)
                            len = ExifTool.Get64u(segDataPt, 16)
                            hdrLen = 16
                        else
                            hdrLen = 8
                        end
                        if not jumbfChunk[type] then jumbfChunk[type] = { [0] = '' } end
                        if len < hdrLen then
                            self:Warn('Invalid JUMBF segment')
                        elseif jumbfChunk[type][seq] ~= nil and #jumbfChunk[type][seq] ~= 0 then
                            self:Warn('Duplicate JUMBF sequence number')
                        elseif seq > 10000 then
                            self:Warn('Invalid JUMBF sequence number')
                        else
                            if seq == 0 then self:Warn('Incorrect JUMBF sequence numbering (should start from 1, not 0)') end
                            -- add to list of JUMBF chunks
                            jumbfChunk[type][seq] = substr(segDataPt, 8 + hdrLen)
                            -- check to see if we have a complete JUMBF box
                            local size = hdrLen
                            for i = 0, lastIndex(jumbfChunk[type]) do
                                if jumbfChunk[type][i] == nil then size = 0 break end
                                size = size + #jumbfChunk[type][i]
                            end
                            if size == len then
                                local buff = { substr(segDataPt, 8, hdrLen) }
                                for i = 0, lastIndex(jumbfChunk[type]) do buff[#buff + 1] = jumbfChunk[type][i] end
                                buff = table.concat(buff)
                                dirInfo.DataPt = buff
                                dirInfo.DataPos = segPos + 8 -- (shows correct offsets for single-segment JUMBF)
                                dirInfo.DataLen = size
                                dirInfo.DirLen = size
                                dirInfo.DirName = 'JUMBF'
                                local tagTablePtr = ExifTool.GetTagTable('lexiftool.Jpeg2000.Main')
                                self:ProcessDirectory(dirInfo, tagTablePtr)
                                jumbfChunk[type] = nil
                            end
                        end
                    end
                end
            elseif marker == 0xec then          -- APP12 (Ducky, Picture Info)
                if perl.matches(segDataPt, [[^Ducky]]) then
                    dumpType = 'Ducky'
                    DirStart(dirInfo, 5)
                    local tagTablePtr = ExifTool.GetTagTable('lexiftool.APP12.Ducky')
                    self:ProcessDirectory(dirInfo, tagTablePtr)
                else
                    local tagTablePtr = ExifTool.GetTagTable('lexiftool.APP12.PictureInfo')
                    if perlTruthy(self:ProcessDirectory(dirInfo, tagTablePtr)) then dumpType = 'Picture Info' end
                end
            elseif marker == 0xed then          -- APP13 (Photoshop, Adobe_CM)
                local isOld
                -- (upstream sets $isOld inside the condition:
                --  `/^$psAPP13hdr/ or (/^$psAPP13old/ and $isOld=1)`)
                if not perl.isMatchDyn(segDataPt, '^' .. psAPP13hdr) and
                    perl.isMatchDyn(segDataPt, '^' .. psAPP13old) then isOld = 1 end
                if perl.isMatchDyn(segDataPt, '^' .. psAPP13hdr) or isOld then
                    dumpType = 'Photoshop'
                    -- add this data to the combined data if it exists
                    local dataPt = segDataPt
                    if combinedSegData ~= nil then
                        combinedSegData = combinedSegData .. substr(segDataPt, #psAPP13hdr)
                        dataPt = combinedSegData
                    end
                    -- peek ahead to see if the next segment is photoshop data too
                    if nextMarker == marker and perl.isMatchDyn(nextSegDataPt, '^' .. psAPP13hdr) then
                        -- initialize combined data if necessary
                        if combinedSegData == nil then combinedSegData = segDataPt end
                        -- (will handle the Photoshop data the next time around)
                    else
                        local hdrLen = isOld and 27 or 14
                        -- process APP13 Photoshop record
                        local tagTablePtr = ExifTool.GetTagTable('lexiftool.Photoshop.Main')
                        local dirInfo = {
                            DataPt   = dataPt,
                            DataPos  = segPos,
                            DataLen  = #dataPt,
                            DirStart = hdrLen,  -- directory starts after identifier
                            DirLen   = #dataPt - hdrLen,
                            Parent   = markerName,
                        }
                        self:ProcessDirectory(dirInfo, tagTablePtr)
                        combinedSegData = nil
                    end
                elseif perl.matches(segDataPt, [[^Adobe_CM]]) then
                    dumpType = 'Adobe_CM'
                    ExifTool.SetByteOrder('MM')
                    local tagTablePtr = ExifTool.GetTagTable('lexiftool.JPEG.AdobeCM')
                    DirStart(dirInfo, 8)
                    self:ProcessDirectory(dirInfo, tagTablePtr)
                end
            elseif marker == 0xee then          -- APP14 (Adobe)
                if perl.matches(segDataPt, [[^Adobe]]) then
                    -- extract as a block if requested, or if copying tags from file
                    if req.adobe or
                        -- (not extracted normally, so check TAGS_FROM_FILE)
                        (self.TAGS_FROM_FILE and not (self.EXCL_TAG_LOOKUP and self.EXCL_TAG_LOOKUP.adobe))
                    then
                        self:FoundTag('Adobe', segDataPt)
                    end
                    dumpType = 'Adobe'
                    ExifTool.SetByteOrder('MM')
                    local tagTablePtr = ExifTool.GetTagTable('lexiftool.JPEG.Adobe')
                    DirStart(dirInfo, 5)
                    self:ProcessDirectory(dirInfo, tagTablePtr)
                end
            elseif marker == 0xef then          -- APP15 (GraphicConverter)
                local q = perl.matches(segDataPt, [[^Q\s*(\d+)]])
                if q and length == 4 then
                    dumpType = 'GraphicConverter'
                    local tagTablePtr = ExifTool.GetTagTable('lexiftool.JPEG.GraphConv')
                    self:HandleTag(tagTablePtr, 'Q', q)
                end
            elseif marker == 0xfe then          -- COM (JPEG comment)
                dumpType = 'Comment'
                segDataPt = perl.subst(segDataPt, [[\0+$]], '')    -- some dumb softwares add null terminators
                self:FoundTag('Comment', segDataPt)
            elseif marker == 0x64 then          -- CME (J2C comment and extension)
                dumpType = 'Comment'
                if length > 2 then
                    local reg = unpack_('n', segDataPt) -- get registration value
                    local val = substr(segDataPt, 2)
                    if reg == 1 then val = self:Decode(val, 'Latin') end
                    -- (actually an extension for $reg==65535, but store as binary comment)
                    self:FoundTag('Comment', (reg == 0 or reg == 65535) and { ref = 'SCALAR', value = val } or val)
                end
            elseif marker == 0x51 then          -- SIZ (J2C)
                local w, h = unpack_('x2N2', segDataPt)
                if not gotSize then
                    gotSize = 1
                    self:FoundTag('ImageWidth', w)
                    self:FoundTag('ImageHeight', h)
                end
            elseif (marker & 0xf0) ~= 0xe0 then
                dumpType = markerName .. ' segment'
                desc = '[JPEG ' .. markerName .. ']'   -- (other known JPEG segments)
            end
            if dumpType ~= nil then
                if useJpegMain then
                    local tagTablePtr = ExifTool.GetTagTable('lexiftool.JPEG.Main')
                    self:HandleTag(tagTablePtr, markerName, segDataPt)
                end
                if dumpType == '' and (perlTruthy(options.Unknown) or perlTruthy(options.Validate)) then
                    local c1 = perl.matches(segDataPt, [[^([\x20-\x7e]{1,20})\0]])
                    local str = c1 and (" '" .. c1 .. "'") or ''
                    -- luacheck: ignore 321 (upstream never sets $xtra either)
                    if not xtra then xtra = 'segment' end
                    self:Warn('Unknown ' .. markerName .. str .. ' ' .. xtra, 1)
                end
                if htmlDump then
                    if not desc then desc = markerName .. (dumpType ~= '' and (' ' .. dumpType) or '') .. ' segment' end
                    self:HDump(segPos - 4, length + 4, desc, tip, 0x08)
                    dumpEnd = segPos + length
                end
            end
        end
        ::nextMarker::
    end
    ::lastMarker::
    -- print verbose hash message if necessary
    if perlTruthy(hashsize) and perlTruthy(verbose) then
        print(out, indent .. '(ImageDataHash: ' .. hashsize .. ' bytes of JPEG image data)\n')
    end
    -- calculate JPEGDigest if requested
    if next(dqt) then
        require('lexiftool.JPEGDigest').Calculate(self, dqt, subSampling)
    end
    -- issue necessary warnings
    if next(jumbfChunk) then self:Warn('Invalid JUMBF size or missing JUMBF chunk') end
    if iccChunkCount ~= nil then self:Warn('Incomplete ICC_Profile record', 1) end
    if flirCount ~= nil then self:Warn('Incomplete FLIR record', 1) end
    if self.PreviewError then self:Warn('Error reading PreviewImage', 1) end
    if not success then self:Warn('JPEG format error') end
    if #path > pn then path[#path] = nil end
    return 1
end
-- luacheck: pop

--------------------------------------------------------------------------------
-- Composite tags
--------------------------------------------------------------------------------
-- (the value BuildCompositeTags stores for a Composite tag: upstream's
--  \%tagKey, the hash of Require/Desire index => tag key, which GetValue
--  recognizes as `ref $val eq 'HASH'` -- here the `ref` of this metatable)
CompositeKeys = { __index = { ref = 'HASH' } }

-- WriteBinaryData (the write-side counterpart of ProcessBinaryData) lives in
-- lexiftool.Writer, matching the upstream module layout (Writer.pl).

--------------------------------------------------------------------------------
-- TIFF / EXIF dispatch
--------------------------------------------------------------------------------
--------------------------------------------------------------------------------
-- Extract metadata from an Exiv2 EXV file
-- Inputs: 0) ExifTool object reference, 1) dirInfo ref with RAF set
-- Returns: 1 on success, 0 if this wasn't a valid JPEG file
function ExifTool:ProcessEXV(dirInfo)
    return self:ProcessJPEG(dirInfo)
end

--------------------------------------------------------------------------------
-- Process EXIF file
-- Inputs/Returns: same as ProcessTIFF
function ExifTool:ProcessEXIF(dirInfo, tagTablePtr)
    return self:ProcessTIFF(dirInfo, tagTablePtr)
end

--------------------------------------------------------------------------------
-- Process TIFF data (wrapper for DoProcessTIFF to allow re-entry)
-- Inputs: 0) ExifTool object ref, 1) dirInfo ref, 2) optional tag table ref
-- Returns: 1 if this looked like a valid EXIF block, 0 otherwise, or -1 on write error
function ExifTool:ProcessTIFF(dirInfo, tagTablePtr)
    local exifData = self.EXIF_DATA
    local exifPos = self.EXIF_POS
    local rtnVal = self:DoProcessTIFF(dirInfo, tagTablePtr)
    -- restore original EXIF information (in case ProcessTIFF is nested)
    if exifData ~= nil then
        self.EXIF_DATA = exifData
        self.EXIF_POS = exifPos
    end
    return rtnVal
end

--------------------------------------------------------------------------------
-- Process TIFF data as a sub-document (upstream ProcessSubTIFF)
-- Inputs: 0) ExifTool object ref, 1) dirInfo ref, 2) optional tag table ref
-- Returns: 1 if this looked like a valid EXIF block, 0 otherwise
function ExifTool.ProcessSubTIFF(self, dirInfo, tagTablePtr)
    self.DOC_COUNT = (self.DOC_COUNT or 0) + 1
    self.DOC_NUM = self.DOC_COUNT
    local rtnVal = self:ProcessTIFF(dirInfo, tagTablePtr)
    self.DOC_NUM = nil
    return rtnVal
end

--------------------------------------------------------------------------------
-- Process TIFF data
-- Inputs: 0) ExifTool object ref, 1) dirInfo ref, 2) optional tag table ref
-- Returns: 1 if this looked like a valid EXIF block, 0 otherwise, or -1 on write error
function ExifTool:DoProcessTIFF(dirInfo, tagTablePtr)
    local dataPt = dirInfo.DataPt
    local fileType = dirInfo.Parent or ''
    local raf = dirInfo.RAF
    local base = perlTruthy(dirInfo.Base) and dirInfo.Base or 0
    local outfile = dirInfo.OutFile
    local err, sig, canonSig, otherSig
    -- (Writer.pl is loaded only when writing, as upstream's AUTOLOAD would)
    local Writer = outfile and require('lexiftool.Writer')

    -- attempt to read TIFF header
    if raf then
        self.EXIF_DATA = ''
        if outfile then
            if not raf:Seek(0, 0) then return 0 end
            if perlTruthy(base) then
                local n
                n, dataPt = raf:Read(base)
                if n ~= base then return 0 end
                if not Writer.Write(outfile, dataPt) then err = 1 end
            end
        else
            if not raf:Seek(base, 0) then return 0 end
        end
        -- extract full EXIF block (for block copy) from EXIF file
        local amount = fileType == 'EXIF' and 65536 * 8 or 8
        local n
        n, self.EXIF_DATA = raf:Read(amount)
        if n < 8 then
            if n > 0 or not outfile or fileType ~= 'EXIF' then return 0 end
            -- create EXIF file from scratch
            self.EXIF_DATA = nil
            raf = nil
        end
        if n > 8 then
            raf:Seek(8, 0)
            if n == amount then
                self.EXIF_DATA = substr(self.EXIF_DATA, 0, 8)
                self:Warn('EXIF too large to extract as a block') --(shouldn't happen)
            end
        end
    elseif dataPt and perl.length(dataPt) > 0 then
        -- save a copy of the EXIF data
        local dirStart = perlTruthy(dirInfo.DirStart) and dirInfo.DirStart or 0
        local dirLen = perlTruthy(dirInfo.DirLen) and dirInfo.DirLen or (perl.length(dataPt) - dirStart)
        if dirLen > 0 or not outfile then
            self.EXIF_DATA = substr(dataPt, dirStart, dirLen)
        else
            self.EXIF_DATA = nil -- create from scratch;
        end
        if perlTruthy(self.OPTIONS.Verbose) and perl.length(self.INDENT) > 2 and not outfile then
            self:VerboseDir('TIFF')
        end
    elseif outfile then
        self.EXIF_DATA = nil  -- create from scratch
    else
        self.EXIF_DATA = ''
    end
    if self.EXIF_DATA == nil then
        -- set default byte order for creating new GPS in CR3 images
        local defaultByteOrder
        if dirInfo.DirName and dirInfo.DirName == 'GPS' then
            defaultByteOrder = self.SaveExifByteOrder
        end
        -- create TIFF information from scratch
        if Writer.SetPreferredByteOrder(self, defaultByteOrder) == 'MM' then
            self.EXIF_DATA = "MM\0\x2a\0\0\0\x08"
        else
            self.EXIF_DATA = "II\x2a\0\x08\0\0\0"
        end
    end
    self.EXIF_POS = base + (self.BASE or 0)
    if self.FIRST_EXIF_POS == nil then self.FIRST_EXIF_POS = self.EXIF_POS end
    -- (a Lua string is a value: dataPt is re-read from EXIF_DATA wherever
    --  upstream's `$dataPt = \$$self{EXIF_DATA}` would see a change)
    dataPt = self.EXIF_DATA

    -- set byte ordering
    local byteOrder = substr(dataPt, 0, 2)
    if not ExifTool.SetByteOrder(byteOrder) then return 0 end

    -- verify the byte ordering
    local identifier = ExifTool.Get16u(dataPt, 2)
    -- identifier is 0x2a for TIFF (but 0x4f52, 0x5352 or ?? for ORF)
  -- no longer do this because various files use different values
  -- (TIFF=0x2a, RW2/RWL=0x55, HDP=0xbc, BTF=0x2b, ORF=0x4f52/0x5352/0x????)
  --  return 0 unless $identifier == 0x2a;
    if fileType == 'APP1' and identifier ~= 0x2a then self:Warn('Invalid magic number in EXIF TIFF header') end

    -- get offset to IFD0
    if perl.length(dataPt) < 8 then return 0 end
    local offset = ExifTool.Get32u(dataPt, 4)
    if offset < 8 then return 0 end -- (`$offset >= 8 or return 0`)

    if raf then
        -- check for canon or EXIF signature
        -- (Canon CR2 images should have an offset of 16, but it may be
        --  greater if edited by PhotoMechanic)
        if identifier == 0x2a and offset >= 16 then
            local n
            n, sig = raf:Read(8)
            if n ~= 8 then return 0 end
            self.EXIF_DATA = self.EXIF_DATA .. sig
            dataPt = self.EXIF_DATA
            if perl.isMatch(sig, [[^(CR\x02\0|\xba\xb0\xac\xbb|ExifMeta)]]) then
                if sig == 'ExifMeta' then
                    fileType = 'EXIF'
                    self:SetFileType(fileType)
                    otherSig = sig
                else
                    fileType = perl.isMatch(sig, '^CR') and 'CR2' or 'Canon 1D RAW'
                    canonSig = sig
                end
                if self.HTML_DUMP then self:HDump(base+8, 8, '[' .. fileType .. ' header]') end
            end
        elseif identifier == 0x55 and perl.isMatch(fileType, [[^(RAW|RW2|RWL|TIFF)$]]) then
            -- panasonic RAW, RW2 or RWL file
            local magic
            -- test for RW2/RWL magic number
            -- (`$raf->Read($magic, 16)` inside the condition: read first)
            local n = 0
            if offset >= 0x18 then n, magic = raf:Read(16) end
            if offset >= 0x18 and perlTruthy(n) and
                magic == "\x88\xe7\x74\xd8\xf8\x25\x1d\x4d\x94\x7a\x6e\x77\x82\x2b\x5d\x6a"
            then
                if fileType ~= 'RWL' then fileType = 'RW2' end
                if self.HTML_DUMP then self:HDump(base + 8, 16, '[RW2/RWL header]') end
                otherSig = magic -- save signature for writing
            else
                fileType = 'RAW'
            end
            tagTablePtr = ExifTool.GetTagTable('lexiftool.PanasonicRaw.Main')
        elseif fileType == 'TIFF' then
            if identifier == 0x2b then
                -- this looks like a BigTIFF image
                raf:Seek(0)
                local result = require('lexiftool.BigTIFF').ProcessBTF(self, dirInfo)
                if perlTruthy(result) then
                    if self.MultiPage then self:FoundTag('PageCount', self.PageCount) end
                    return 1
                end
            elseif identifier == 0x4f52 or identifier == 0x5352 then
                -- Olympus ORF image (set FileType now because base type is 'ORF')
                fileType = 'ORF'
                self:SetFileType(fileType)
            elseif identifier == 0x4352 then
                fileType = 'DCP'
            elseif byteOrder == 'II' and (identifier & 0xff) == 0xbc then
                fileType = 'HDP'  -- Windows HD Photo file
                -- check version number
                local ver = ExifTool.Get8u(dataPt, 3)
                if ver > 1 then
                    self:Error('Windows HD Photo version ' .. ver .. ' files not yet supported')
                    return 1
                end
            end
        elseif fileType == 'ARW' then
            self.LOW_PRIORITY_DIR.IFD1 = 1 -- lower priority of IFD1 tags in ARW files
        end
        -- we have a valid TIFF (or whatever) file
        if perlTruthy(fileType) and not self.VALUE.FileType then
            local lookup = fileTypeLookup[fileType]
            if type(lookup) ~= 'table' and lookup then lookup = fileTypeLookup[lookup] end
            -- use file extension to pre-determine type if extension is TIFF-based or type is RAW
            local baseType = ''
            if lookup then baseType = type(lookup[1]) == 'table' and lookup[1][1] or lookup[1] end
            local t
            if baseType == 'TIFF' or perl.isMatch(fileType, 'RAW') then t = fileType end
            self:SetFileType(t)
        end
        -- don't process file if FastScan > 2
        if not outfile and perlTruthy(self.OPTIONS.FastScan) and perl.num(self.OPTIONS.FastScan) > 2 then return 1 end
    end
    -- (accommodate CR3 images which have a TIFF directory with ExifIFD at the top level)
    local ifdName = (dirInfo.DirName and perl.isMatch(dirInfo.DirName, [[^(ExifIFD|GPS)$]])) and dirInfo.DirName or 'IFD0'
    if not tagTablePtr or tagTablePtr.GROUPS[0] == 'EXIF' then
        if not outfile then self:FoundTag('ExifByteOrder', byteOrder) end
        self.ExifByteOrder = byteOrder
    elseif tagTablePtr.GROUPS[0] == 'MakerNotes' then -- (for writing CR3 maker notes)
        ifdName = tagTablePtr.GROUPS[0]
    else
        ifdName = tagTablePtr.GROUPS[1]
    end
    if self.HTML_DUMP then
        local tip = sprintf("Byte order: %s endian\nIdentifier: 0x%.4x\n" .. ifdName .. " offset: 0x%.4x",
                          (byteOrder == 'II') and 'Little' or 'Big', identifier, offset)
        self:HDump(base, 8, 'TIFF header', tip, 0)
    end
    -- remember where we found the TIFF data (APP1, APP3, TIFF, NEF, etc...)
    self.TIFF_TYPE = fileType

    -- get reference to the main EXIF table
    tagTablePtr = tagTablePtr or ExifTool.GetTagTable('lexiftool.Exif.Main')

    -- build directory information hash
    local dirInfo2 = {
        Base     = base,
        DataPt   = dataPt,
        DataLen  = perl.length(dataPt),
        DataPos  = 0,
        DirStart = offset,
        DirLen   = perl.length(dataPt) - offset,
        RAF      = raf,
        DirName  = ifdName,
        Parent   = fileType,
        ImageData= 'Main', -- set flag to get information to copy main image data later
        Multi    = dirInfo.Multi,
    }

    -- extract information from the image
    if not outfile then
        -- process the directory
        self:ProcessDirectory(dirInfo2, tagTablePtr)
        -- process GeoTiff information if available
        if self.VALUE.GeoTiffDirectory then
            require('lexiftool.GeoTiff').ProcessGeoTiff(self)
        end
        -- process information in recognized trailers
        if raf then
            local trailInfo = self:IdentifyTrailer(raf)
            if trailInfo then
                -- scan to find AFCP if necessary (Note: we are scanning
                -- from a random file position in the TIFF)
                trailInfo.ScanForTrailer = 1
                self:ProcessTrailers(trailInfo)
            end
            -- dump any other known trailer (eg. A100 RAW Data)
            if self.HTML_DUMP and self.KnownTrailer then
                local known = self.KnownTrailer
                raf:Seek(0, 2)
                local len = raf:Tell() - known.Start
                if trailInfo then len = len - trailInfo.Offset end  -- account for other trailers
                if len > 0 then self:HDump(known.Start, len, '[' .. known.Name .. ']') end
           end
        end
        -- update FileType if necessary now that we know more about the file
        if perlTruthy(self.DNGVersion) and self.FILE_TYPE == 'TIFF' and not perl.isMatch(self.FileType, [[^(DNG|GPR)$]]) then
            -- override whatever FileType we set since we now know it is DNG
            self.TIFF_TYPE = 'DNG'
            self:OverrideFileType(self.TIFF_TYPE)
        end
        if self.TIFF_TYPE == 'TIFF' then
            if self.MultiPage then self:FoundTag('PageCount', self.PageCount) end
        elseif self.TIFF_TYPE == 'NRW' and self.VALUE.NEFLinearizationTable then
            -- fix NEF type if misidentified as NRW
            self.TIFF_TYPE = 'NEF'
            self:OverrideFileType(self.TIFF_TYPE)
        end
        if rawget(self, 'ImageDataHash') and perlTruthy(self.A100DataOffset) and raf:Seek(self.A100DataOffset, 0) then
            self:ImageDataHash(raf, nil, 'A100')
        end
        return 1
    end
--
-- rewrite the image
--
    if dirInfo.NoTiffEnd then
        self.TIFF_END = nil
    else
        -- initialize TIFF_END so it will be updated by WriteExif()
        self.TIFF_END = 0
    end
    if canonSig then
        -- write Canon CR2 specially because it has a header we want to preserve,
        -- and possibly trailers added by the Canon utilities and/or PhotoMechanic
        dirInfo2.OutFile = outfile
        if not perlTruthy(require('lexiftool.CanonRaw').WriteCR2(self, dirInfo2, tagTablePtr)) then err = 1 end
    else
        -- write TIFF header (8 bytes [plus optional signature] followed by IFD)
        if fileType == 'EXIF' then
            otherSig = 'ExifMeta' -- force this signature for all EXIF files
        elseif otherSig == nil then
            otherSig = ''
        end
        local offset_ = 8 + perl.length(otherSig)
        -- construct tiff header
        -- (\$header: WriteExif appends to it, so it goes as a carray)
        local header = carray.new('char'):append(substr(dataPt, 0, 4), ExifTool.Set32u(offset_), otherSig)
        dirInfo2.NewDataPos = offset_
        dirInfo2.HeaderPtr = header
        -- preserve padding between image data blocks in ORF images
        -- (otherwise dcraw has problems because it assumes fixed block spacing)
        if fileType == 'ORF' or identifier ~= 0x2a then dirInfo2.PreserveImagePadding = 1 end
        local newData = Writer.WriteDirectory(self, dirInfo2, tagTablePtr)
        if newData == nil then
            err = 1
        elseif perl.length(newData) > 0 then
            -- update header length in case more was added
            local hdrLen = perl.length(header)
            if hdrLen ~= 8 then
                ExifTool.Set32u(hdrLen, header, 4)
                -- also update preview fixup if necessary
                local pi = self.PREVIEW_INFO
                if pi and pi.Fixup then pi.Fixup.Start = pi.Fixup.Start + hdrLen - 8 end
            end
            if self.TIFF_TYPE == 'ARW' and not err then
                -- write any required ARW trailer and patch other ARW quirks
                -- (\$newData: FinishARW patches it in place, so it goes as a carray)
                local errStr = require('lexiftool.Sony').FinishARW(self, dirInfo, carray.new('char'):append(newData),
                                                                   dirInfo2.ImageData)
                if errStr then self:Error(errStr) end
                dirInfo2.ImageData = nil -- (was copied by FinishARW)
            else
                if not Writer.Write(outfile, header, newData) then err = 1 end
            end
            newData = nil -- luacheck: ignore 311 (free memory)
        end
        -- copy over image data now if necessary
        if type(dirInfo2.ImageData) == 'table' and not err then
            if not perlTruthy(Writer.CopyImageData(self, dirInfo2.ImageData, outfile)) then err = 1 end
            dirInfo2.ImageData = nil
        end
    end
    -- make local copy of TIFF_END now (it may be reset when processing trailers)
    local tiffEnd = self.TIFF_END
    self.TIFF_END = nil

    -- rewrite trailers if they exist
    if raf and perlTruthy(tiffEnd) and not err then
        local buf, trailInfo
        if not raf:Seek(0, 2) then err = 1 end
        local extra = raf:Tell() - tiffEnd
        -- check for trailer and process if possible
        while true do -- luacheck: ignore 512 (upstream's `for (;;)` is a cheap 'goto')
            if extra <= 12 then break end
            raf:Seek(tiffEnd)  -- seek back to end of image
            trailInfo = self:IdentifyTrailer(raf)
            if not trailInfo then break end
            local tbuf = { value = carray.new('char') }
            trailInfo.OutFile = tbuf    -- rewrite trailer(s)
            trailInfo.ScanForTrailer = 1   -- scan for AFCP if necessary
            self.TrailerStart = tiffEnd
            -- rewrite all trailers to buffer
            if not perlTruthy(self:ProcessTrailers(trailInfo)) then
                trailInfo = nil
                err = 1
                break
            end
            -- calculate unused bytes before trailer
            extra = perl.num(trailInfo.DataPos) - tiffEnd
            break -- yes, the 'for' loop was just a cheap 'goto'
        end
        -- ignore a single zero byte if used for padding
        if extra > 0 and tiffEnd % 2 == 1 then
            if not raf:Seek(tiffEnd, 0) then err = 1 end
            local n
            n, buf = raf:Read(1)
            if not perlTruthy(n) then err = 1 end
            if buf ~= nil and buf == "\0" then extra = extra - 1; tiffEnd = tiffEnd + 1 end
        end
        if extra > 0 then
            local known = self.KnownTrailer
            if self.DEL_GROUP.Trailer and not known then
                self:VPrint(0, '  Deleting unknown trailer (' .. extra .. " bytes)\n")
                self.CHANGED = (self.CHANGED or 0) + 1
            elseif known then
                self:VPrint(0, '  Copying ' .. known.Name .. ' (' .. extra .. " bytes)\n")
                if not raf:Seek(tiffEnd, 0) then err = 1 end
                if not perlTruthy(Writer.CopyBlock(raf, outfile, extra)) then err = 1 end
            else
                if not raf:Seek(tiffEnd, 0) then err = 1 end
                -- preserve unknown trailer only if it contains non-null data
                -- (Photoshop CS adds a trailer with 2 null bytes)
                local size = extra
                while true do
                    local n = size > 65536 and 65536 or size
                    local got
                    got, buf = raf:Read(n)
                    if got ~= n then err = 1; break end
                    if perl.isMatch(buf, "[^\\0]") then
                        self:VPrint(0, '  Preserving unknown trailer (' .. extra .. " bytes)\n")
                        -- copy the trailer since it contains non-null data
                        if size ~= extra then
                            if not Writer.Write(outfile, ("\0"):rep(extra-size)) then err = 1; break end
                        end
                        if not Writer.Write(outfile, buf) then err = 1; break end
                        if size > n then
                            if not perlTruthy(Writer.CopyBlock(raf, outfile, size-n)) then err = 1 end
                        end
                        break
                    end
                    size = size - n
                    if size <= 0 then
                        self:VPrint(0, '  Deleting blank trailer (' .. extra .. " bytes)\n")
                        break
                    end
                end
            end
        end
        -- write trailer buffer if necessary
        if trailInfo then
            if not perlTruthy(Writer.WriteTrailerBuffer(self, trailInfo, outfile)) then err = 1 end
        end
        -- add any new trailers we are creating
        local trailPt = Writer.AddNewTrailers(self)
        if trailPt then
            if not Writer.Write(outfile, trailPt.value) then err = 1 end
        end
    end
    -- check DNG version
    if perlTruthy(self.DNGVersion) then
        local ver = self.DNGVersion
        -- currently support up to DNG version 1.7
        local ok, v1, v2 = perl.isMatch(ver, [[^(\d+) (\d+)]])
        if not (ok and perl.num(v1 .. '.' .. v2) <= 1.7) then
            ver = (perl.tr(ver, ' ', '.'))
            self:Error('DNG Version ' .. ver .. ' not yet tested', 1)
        end
    end
    return err and -1 or 1
end

--------------------------------------------------------------------------------
-- Return list of tag table keys (ignoring special keys)
-- Inputs: 0) reference to tag table
-- Returns: List of table keys (unsorted)
function ExifTool.TagTableKeys(tagTablePtr)
    -- (port: util.dropKeys of lexiftool.util, src/lexiftool/util.c, runs
    --  exactly these lines in C, in place on the list perl.keys returns:
    --  TagTableKeys is hot when writing, GetAddDirHash runs it for every
    --  directory, on Exif::Main's several hundred keys)
    -- local keyList = { }
    -- -- (local $_: k)
    -- for _, k in ipairs(perl.keys(tagTablePtr)) do
    --     if not specialTags[k] then keyList[#keyList + 1] = k end
    -- end
    -- return keyList
    return util.dropKeys(perl.keys(tagTablePtr), specialTags)
end

--------------------------------------------------------------------------------
-- GetTagTable
-- Inputs: 0) table name
-- Returns: tag table reference, or undefined if not found
-- Notes: Always use this function instead of requiring module and using table
-- directly since this function also does the following the first time the table
-- is loaded:
-- - requires new module if necessary
-- - generates default GROUPS hash and Group 0 name from module name
-- - registers Composite tags if Composite table found
-- - saves descriptions for tags in specified table
-- - generates default TAG_PREFIX to be used for unknown tags
--
-- (port: a table is named after its Lua module,
--  'lexiftool.Exif.Main' for Image::ExifTool::Exif::Main; the derived names
--  below (SHORT_NAME, the default groups, TAG_PREFIX) come from upstream's
--  spelling of the name, perlTableName)

-- (port: upstream's spelling of a table name -- as a config file names it,
--  otherwise 'lexiftool.X.Y' is Image::ExifTool::X::Y, the tables of
--  ExifTool.pm itself are 'lexiftool.ExifTool.Y', and QuickTimeStream.pl's
--  tables are in package QuickTime)
function perlTableName(tableName)
    local perlName = configTableNames[tableName]
    if perlName then return perlName end
    local rest = tableName:match('^lexiftool%.(.*)$')
    if not rest then return tableName end
    rest = rest:match('^ExifTool%.(.*)$') or rest
    rest = rest:gsub('^QuickTimeStream%.', 'QuickTime.')
    return 'Image::ExifTool::' .. rest:gsub('%.', '::')
end

-- (port: upstream's symbolic `%$tableName` -- the table, if a loaded module
--  (or a config file) defines it; nothing is loaded here)
function tableByName(tableName)
    if tableName == 'lexiftool.ExifTool.Extra' then return ExifTool.Extra end
    if tableName == 'lexiftool.ExifTool.Composite' then return ExifTool.Composite end
    if tableName == 'lexiftool.ExifTool.UserParam' then return ExifTool.UserParam end
    local modName, rest = tableName:match('^lexiftool%.([^%.]+)%.(.*)$')
    if modName == 'JFIF' then return ExifTool.JFIF[rest] end
    -- (the two JPEG package hashes ExifTool.pm defines, see ExifTool.JPEG)
    if modName == 'JPEG' and ExifTool.JPEG[rest] then return ExifTool.JPEG[rest] end
    -- (the tables of upstream's package Image::ExifTool::UserDefined, which a
    --  config file or the calling script defines -- there is no module file
    --  behind them, see ExifTool.UserDefinedTables)
    if modName == 'UserDefined' then return ExifTool.UserDefinedTables[rest] end
    local mod = modName and package.loaded['lexiftool.' .. modName]
    if type(mod) == 'table' and mod[rest] then return mod[rest] end
    -- (a package hash of a config file, see UserDefinedPackageTables)
    local pkgTable = ExifTool.UserDefinedPackageTables[tableName]
    if pkgTable and next(pkgTable) ~= nil then return pkgTable end
    return nil
end

function ExifTool.GetTagTable(tableName)
    if not perlTruthy(tableName) then return nil end
    local table_ = allTables[tableName]

    if not table_ then
        -- (no strict 'refs')
        if not tableByName(tableName) then
            -- try to load module for this table
            local module = tableName:match('^lexiftool%.([^%.]+)%.')
            if module then
                -- (port: loadModule keeps the require error to itself, where
                --  upstream does `$@ and warn $@`)
                if loadModule(module) and not tableByName(tableName) then
                    -- load additional modules if required
                    if module == 'XMP' then
                        loadModule('XMP2')
                    end
                    -- (QuickTimeStream.pl, which upstream requires for
                    --  Image::ExifTool::QuickTime::Stream, is the module of the
                    --  'lexiftool.QuickTimeStream.*' tables here)
                end
            end
            if not tableByName(tableName) then perl.warn("Can't find table " .. perlTableName(tableName) .. "\n") return nil end
        end
        table_ = tableByName(tableName)
        -- (use strict 'refs')
        if table_.INIT_TABLE then table_.INIT_TABLE(table_) end
        table_.TABLE_NAME = tableName   -- set table name
        local perlName = perlTableName(tableName)  -- (port: upstream's $tableName, see above)
        table_.SHORT_NAME = perl.subst(perlName, '^Image::ExifTool::', '')
        -- (port: a module's Composite table hands its tags to the one merged
        --  %Image::ExifTool::Composite in AddCompositeTags, whose SHORT_NAME is
        --  'Composite' -- a module table looked up here carries that name too)
        if table_.SHORT_NAME:sub(-11) == '::Composite' then table_.SHORT_NAME = 'Composite' end
        -- set default group 0 and 1 from module name unless already specified
        local defaultGroups = table_.GROUPS
        if not defaultGroups then defaultGroups = { } table_.GROUPS = defaultGroups end
        if not (perlTruthy(defaultGroups[0]) and perlTruthy(defaultGroups[1])) then
            local m1 = perl.matches(perlName, [[Image::.*?::([^:]*)]])
            if m1 then
                if not perlTruthy(defaultGroups[0]) then defaultGroups[0] = m1 end
                if not perlTruthy(defaultGroups[1]) then defaultGroups[1] = m1 end
            else
                if not perlTruthy(defaultGroups[0]) then defaultGroups[0] = perlName end
                if not perlTruthy(defaultGroups[1]) then defaultGroups[1] = perlName end
            end
        end
        if not perlTruthy(defaultGroups[2]) then defaultGroups[2] = 'Other' end
        if defaultGroups[0] == 'XMP' or perlTruthy(table_.NAMESPACE) then
            -- initialize some XMP table defaults
            local XMP = loadModule('XMP')
            XMP.RegisterNamespace(table_) -- register all table namespaces
            -- set default write/check procs
            if not table_.WRITE_PROC then table_.WRITE_PROC = XMP.WriteXMP end
            if not table_.CHECK_PROC then table_.CHECK_PROC = XMP.CheckXMP end
            if not table_.LANG_INFO then table_.LANG_INFO = XMP.GetLangInfo end
        end
        -- generate a tag prefix for unknown tags if necessary
        if table_.TAG_PREFIX == nil then
            local tagPrefix
            local m1 = perl.matches(perlName, [[Image::.*?::(.*)::Main]]) or perl.matches(perlName, [[Image::.*?::(.*)]])
            if m1 then
                tagPrefix = perl.subst(m1, '::', '_', 'g')
            else
                tagPrefix = perlName
            end
            table_.TAG_PREFIX = tagPrefix
        end
        -- set up the new table
        ExifTool.SetupTagTable(table_)
        -- add any user-defined tags (except Composite tags, which are handled specially)
        local UserDefined = ExifTool.UserDefined
        if UserDefined and next(UserDefined) ~= nil and UserDefined[tableName] and table_ ~= ExifTool.Composite then
            for _, tagID in ipairs(ExifTool.TagTableKeys(UserDefined[tableName])) do
                if ExifTool.specialTags[tagID] then goto next end
                table_[tagID] = nil -- replace any existing entry
                ExifTool.AddTagToTable(table_, tagID, UserDefined[tableName][tagID], 1)
                ::next::
            end
        end
        -- remember order we loaded the tables in
        perl.push(tableOrder, tableName)
        -- insert newly loaded table into list
        allTables[tableName] = table_
    end
    -- must check each time to add UserDefined Composite tags because the Composite table
    -- may be loaded before the UserDefined tags are available
    local UserDefined = ExifTool.UserDefined
    if table_ == ExifTool.Composite and not (table_.VARS and table_.VARS.LOADED_USERDEFINED) and
        UserDefined and next(UserDefined) ~= nil and UserDefined[tableName]
    then
        local userComp = UserDefined[tableName]
        UserDefined[tableName] = nil         -- (must delete first to avoid infinite recursion)
        ExifTool.AddCompositeTags(userComp, 1)
        UserDefined[tableName] = userComp    -- (add back again for adding writable tags later)
        if not table_.VARS then table_.VARS = { } end
        table_.VARS.LOADED_USERDEFINED = 1   -- set flag to avoid doing this again
    end
    return table_
end

--------------------------------------------------------------------------------
-- Get the registry of all loaded tag tables (upstream %allTables, which
-- Writer.pl's LoadAllTables and BuildTagLookup walk).
function ExifTool.GetAllTables()
    return allTables
end

--------------------------------------------------------------------------------
-- Get list of tag information hashes for given tag ID
-- Inputs: 0) Tag table reference, 1) tag ID
-- Returns: Array of tag information references
-- Notes: Generates tagInfo hash if necessary
-- (port: upstream returns a fresh Perl list; every caller here only reads
--  the returned array -- a conditional list is the table's own array anyway
--  -- so the one-element list of a plain tagInfo hash is built once per hash
--  and reused (weak keys: it goes with its tagInfo), and "no tag" is one
--  shared empty list: no table per call. Callers must not modify the list)
local emptyInfoList = setmetatable({}, { __newindex = function()
    error('GetTagInfoList: the empty list is shared', 2)
end })
local singleInfoList = setmetatable({}, { __mode = 'k' })
function singleList(tagInfo)
    local list = { tagInfo }
    singleInfoList[tagInfo] = list
    return list
end

--------------------------------------------------------------------------------
-- Directory processing (ProcessDirectory / ProcessBinaryData)
--------------------------------------------------------------------------------
--------------------------------------------------------------------------------
-- Process an image directory
-- Inputs: 0) ExifTool object reference, 1) directory information reference
--         2) tag table reference, 3) optional reference to processing procedure
-- Returns: Result from processing (1=success)
function ExifTool:ProcessDirectory(dirInfo, tagTablePtr, proc)

    if not (tagTablePtr and dirInfo) then return 0 end
    -- use default proc from tag table or EXIF proc as fallback if no proc specified
    if not proc then proc = tagTablePtr.PROCESS_PROC or loadModule('Exif').ProcessExif end
    -- set directory name from default group0 name if not done already
    local dirName = dirInfo.DirName
    if not perlTruthy(dirName) then
        dirName = tagTablePtr.GROUPS[0]
        if perl.isMatch(dirName, [[^APP\d+$]]) then dirName = tagTablePtr.GROUPS[1] end -- (use specific APP name)
        dirInfo.DirName = dirName
    end

    -- guard against cyclical recursion into the same directory
    if dirInfo.DirStart ~= nil and dirInfo.DataPos ~= nil and
        -- directories don't overlap if the length is zero
        (perlTruthy(dirInfo.DirLen) or dirInfo.DirLen == nil)
    then
        local addr = dirInfo.DirStart + dirInfo.DataPos + (perlTruthy(dirInfo.Base) and dirInfo.Base or 0) + (self.BASE or 0)
        if self.PROCESSED[addr] and not dirInfo.NotDup then
            self:Warn(dirName .. ' pointer references previous ' .. self.PROCESSED[addr] .. ' directory')
            -- patch for bug in Windows phone 7.5 O/S that writes incorrect InteropIFD pointer
            if not (dirName == 'GPS' and self.PROCESSED[addr] == 'InteropIFD') then return 0 end
        end
        if not (tagTablePtr.VARS and tagTablePtr.VARS.ALLOW_REPROCESS) then self.PROCESSED[addr] = dirName end
    end
    local oldOrder = ExifTool.GetByteOrder()
    local save = { self.INDENT, self.DIR_NAME, self.Compression, self.SubfileType }
    self.LIST_TAGS = { }    -- don't build lists across different directories
    self.INDENT = (self.INDENT or '') .. '| '
    self.DIR_NAME = dirName
    if not self.PATH then self.PATH = { } end           -- (Perl autovivifies)
    perl.push(self.PATH, dirName)
    if not self.FOUND_DIR then self.FOUND_DIR = { } end
    self.FOUND_DIR[dirName] = 1

    -- process the directory
    local rtnVal = proc(self, dirInfo, tagTablePtr)

    perl.pop(self.PATH)
    self.INDENT, self.DIR_NAME, self.Compression, self.SubfileType = save[1], save[2], save[3], save[4]
    ExifTool.SetByteOrder(oldOrder)
    return rtnVal
end

--------------------------------------------------------------------------------
-- Get Metadata path
-- Inputs: 0) ExifTool object ref
-- Return: Metadata path string
function ExifTool:MetadataPath()
    return table.concat(self.PATH or {}, '-')
end

--------------------------------------------------------------------------------
-- Get standardized file extension
-- Inputs: 0) file name
-- Returns: standardized extension (all uppercase), or undefined if no extension
function ExifTool.GetFileExtension(filename)
    local fileExt
    local m1 = perlTruthy(filename) and perl.matches(filename, [[(?s)^.*\.([^.]+)$]])
    if m1 then
        fileExt = uc(m1)    -- change extension to upper case
        -- convert TIF extension to TIFF because we use the
        -- extension for the file type tag of TIFF images
        if fileExt == 'TIF' then fileExt = 'TIFF' end
    end
    return fileExt
end
function ExifTool.GetTagInfoList(tagTablePtr, tagID)
    local tagInfo = tagTablePtr[tagID]

    if specialTags[tagID] then
        -- (hopefully this won't happen)
        perl.warn('Tag ' .. perl.str(tagID) .. ' conflicts with internal ExifTool variable in ' .. perl.str(tagTablePtr.TABLE_NAME) .. "\n")
    elseif type(tagInfo) == 'table' then
        if tagInfo[1] == nil then   -- (ref $tagInfo eq 'HASH')
            return singleInfoList[tagInfo] or singleList(tagInfo)
        end
        return tagInfo              -- (ref $tagInfo eq 'ARRAY')
    elseif perlTruthy(tagInfo) then
        -- create hash with name
        tagInfo = { Name = tagInfo }
        tagTablePtr[tagID] = tagInfo
        return singleList(tagInfo)
    end
    return emptyInfoList
end

-- (port helper for the xpcall standing in for upstream's eval of a
--  Condition or conversion: a perl.die comes back as the error object, the
--  eval's $@; a Lua error -- a port bug -- gets its traceback)
function convErrorHandler(e)
    if perl.isDie(e) then return e end
    return debug.traceback(tostring(e), 2)
end

--------------------------------------------------------------------------------
-- Find tag information, processing conditional tags
-- Inputs: 0) ExifTool object reference, 1) tagTable pointer, 2) tag ID
--         3) optional value reference (usually reference to binary data value, but
--            depends on information type), 4) optional format type, 5) optional value count
-- Returns: pointer to tagInfo hash, undefined if none found, or '' if $valPt needed
--          (this port returns `false` where upstream returns '': both are falsy,
--           and both are distinguishable from "not found" -- nil/undef)
-- Notes: You should always call this routine to find a tag in a table because
-- this routine will evaluate conditional tags.
-- Arguments 3-5 are only required if the information type allows $valPt, $format and/or
-- $count in a Condition, and if not given when needed this routine returns ''.
function ExifTool:GetTagInfo(tagTablePtr, tagID, ...)
    local valPt, format, count

    -- (port: the usual entry -- one tag information hash without Condition
    --  and not Unknown -- is what the loop below returns for it on its
    --  first pass, so it is returned right away)
    local info1 = tagTablePtr[tagID]
    if type(info1) == 'table' and info1[1] == nil and not info1.Condition and
       not info1.Unknown and not specialTags[tagID]
    then
        info1.Table = tagTablePtr     -- (port: the table a tagInfo came from)
        return info1
    end
    local infoArray = ExifTool.GetTagInfoList(tagTablePtr, tagID)
    local options = self.OPTIONS
    -- evaluate condition
    for _, tagInfo in ipairs(infoArray) do
        local condition = tagInfo.Condition
        if condition then
            if select('#', ...) > 0 then valPt, format, count = ... end
            -- return '' if $condition =~ /\$(valPt|format|count)\b/ and not defined $valPt;
            -- (the port's conditions are functions: ExifTool.valueCondition
            --  marks those whose upstream string uses the value)
            if ExifTool.valueConditions[condition] and valPt == nil then return false end
            -- set old value for use in condition if needed
            local oldWarn = perl.SIG.__WARN__
            perl.SIG.__WARN__ = ExifTool.SetWarning
            ExifTool.evalWarning = nil
            --### eval Condition ($self, [$valPt, $format, $count])
            local ok, res = perl.xpcall(condition, convErrorHandler, self, valPt, format, count)
            perl.SIG.__WARN__ = oldWarn
            if not ok and not perl.isDie(res) then error(res, 0) end
            if not (ok and perlTruthy(res)) then
                if not ok then ExifTool.evalWarning = res.msg end
                if ExifTool.evalWarning then self:Warn('Condition ' .. tagInfo.Name .. ': ' .. ExifTool.CleanWarning()) end
                goto next
            end
        end
        -- don't return Unknown tags unless that option is set or we are writing (also see forum13716)
        if tagInfo.Unknown and not perlTruthy(options.Unknown) and
            (not self.IsWriting or tagInfo.AddedUnknown) and not
            (perlTruthy(options.Verbose) or self.HTML_DUMP or
            (perlTruthy(options.Validate) and not tagInfo.AddedUnknown))
        then
            return nil
        end
        -- return the tag information we found
        tagInfo.Table = tagTablePtr     -- (port: the table a tagInfo came from)
        do return tagInfo end
        ::next::
    end
    -- generate information for unknown tags (numerical only) if required
    -- (upstream tests `not $tagInfo`: the foreach variable, undef again here)
    local tagInfo
    if (perlTruthy(options.Unknown) or perlTruthy(options.Verbose) or self.HTML_DUMP) and
        perl.isMatch(tagID, [[^\d+$]]) and not self.NO_UNKNOWN
    then
        local printConv
        if tagTablePtr.PRINT_CONV ~= nil then
            printConv = tagTablePtr.PRINT_CONV
        else
            -- limit length of printout (can be very long)
            printConv = function(self_, v) return ExifTool.LimitLongValues(v, self_) end
        end
        local hex = sprintf("0x%.4x", tagID)
        local prefix = tagTablePtr.TAG_PREFIX
        tagInfo = {
            Name = prefix .. '_' .. hex,
            Description = ExifTool.MakeDescription(prefix, hex),
            Unknown = 1,
            Writable = 0,  -- can't write unknown tags
            PrintConv = printConv,
            AddedUnknown = 1,
        }
        -- add tag information to table
        ExifTool.AddTagToTable(tagTablePtr, tagID, tagInfo)
    else
        tagInfo = nil
    end
    return tagInfo
end

--------------------------------------------------------------------------------
-- Add new tag to table (must use this routine to add new tags to a table)
-- Inputs: 0) reference to tag table, 1) tag ID
--         2) [optional] tag name or reference to tag information hash
--         3) [optional] flag to avoid adding prefix when generating tag name
-- Returns: tagInfo ref
-- Notes: - will not override existing entry in table
-- - info need contain no entries when this routine is called
-- - tag name is cleaned if necessary
function ExifTool.AddTagToTable(tagTablePtr, tagID, tagInfo, noPrefix)

    -- generate tag info hash if necessary
    if type(tagInfo) ~= 'table' then tagInfo = perlTruthy(tagInfo) and { Name = tagInfo } or { } end  -- (ref $tagInfo ne 'HASH')

    -- define necessary entries in information hash
    if tagInfo.Groups then
        -- fill in default groups from table GROUPS
        for _, k in ipairs(perl.keys(tagTablePtr.GROUPS or { })) do  -- (local $_: k)
            if perlTruthy(tagInfo.Groups[k]) then goto next end
            tagInfo.Groups[k] = tagTablePtr.GROUPS[k]
            ::next::
        end
    else
        tagInfo.Groups = { }
        for k, v in pairs(tagTablePtr.GROUPS or { }) do tagInfo.Groups[k] = v end
    end
    if tagInfo.Flags then ExifTool.ExpandFlags(tagInfo) end
    tagInfo.GotGroups = 1
    tagInfo.Table = tagTablePtr
    tagInfo.TagID = tagID
    if tagInfo.Hidden == nil then tagInfo.Hidden = 1 end
    if tagTablePtr.AVOID ~= nil and tagInfo.Avoid == nil then
        tagInfo.Avoid = tagTablePtr.AVOID
    end

    local name = tagInfo.Name
    if name == nil then name = tagID end
    name = perl.tr(name, '-_a-zA-Z0-9', '', 'dc')    -- remove illegal characters
    name = ucfirst(name)          -- capitalize first letter
    -- add tag-name prefix if specified and tag name not provided
    if not (tagInfo.Name ~= nil or perlTruthy(noPrefix) or not perlTruthy(tagTablePtr.TAG_PREFIX)) then
        -- make description to prevent tagID from getting mangled by MakeDescription()
        tagInfo.Description = ExifTool.MakeDescription(tagTablePtr.TAG_PREFIX, name)
        name = tagTablePtr.TAG_PREFIX .. '_' .. name
    end
    -- tag names must be at least 2 characters long and prefer them to start with a letter
    if #name < 2 or not perl.isMatch(name, '(?i)^[A-Z]') then name = 'Tag' .. name end
    tagInfo.Name = name
    -- add tag to table, but never override existing entries (could potentially happen
    -- if someone thinks there isn't any tagInfo because a condition wasn't satisfied)
    if not (tagTablePtr[tagID] ~= nil or ExifTool.specialTags[tagID]) then
        tagTablePtr[tagID] = tagInfo
        if perlTruthy(purgeFlag) and tagInfo.Unknown and not tagInfo.SubDirectory then
            perl.push(purgeTags, tagInfo)
        end
    end
    if tagInfo.Unknown then tagInfo.AddedUnknown = 1 end
    return tagInfo
end

--------------------------------------------------------------------------------
-- FoundTag / DeleteTag / GetValue / GetInfo
--------------------------------------------------------------------------------

-- (port helper: upstream's `$value = eval $conv; $@ and $evalWarning = $@`
--  around a RawConv: a perl.die in the conversion leaves the value undefined
--  and becomes the eval warning; a Lua error propagates with its traceback)
function evalRawConv(conv, ...)
    local ok, res = perl.xpcall(conv, convErrorHandler, ...)
    if ok then return res end
    if not perl.isDie(res) then error(res, 0) end
    ExifTool.evalWarning = res.msg
    return nil
end

-- (port helpers for HandleTag: `ref $val eq 'SCALAR' ? $val : \$val` --
--  the buffer a value gives a subdirectory: the referenced string, the value
--  itself (a number as its string), or the table of a list or hash value,
--  which the ProcessProc takes apart again, e.g. DjVu's ProcessAnt; and
--  `length $$dataPt` of such a buffer, 0 for a table)
function valueRef(val)
    if type(val) == 'table' then
        if val.ref == 'SCALAR' then return val.value end
        return val
    end
    if type(val) == 'number' or perl.isUV(val) then return perl.str(val) end
    return val
end
function valueLength(dataPt)
    if type(dataPt) == 'table' then return 0 end
    return perl.length(dataPt)
end

--------------------------------------------------------------------------------
-- Handle simple extraction of new tag information
-- Inputs: 0) ExifTool object ref, 1) tag table reference, 2) tagID, 3) raw value,
--         4-N) parameters hash: Index, DataPt, DataPos, Base, Start, Size, Parent,
--              TagInfo, ProcessProc, RAF, Format, Count, MakeTagInfo
-- Returns: tag key or undef if tag not found or was processed as a SubDirectory
-- Notes: if value is not defined, it is extracted from DataPt using TagInfo
--        Format and Count if provided
-- - set MakeTagInfo to 1 to add tag info for new tags with name made from tag ID,
--   or 2 to add only if Unknown option is set
--
-- (Lua: %parms is the caller's table, nil for none -- it is copied before
--  the verbose section adds its entries, as Perl's %parms is a copy; a
--  SubDirectory.Start is a number or function(self, val, valuePtr); the
--  value-as-buffer of a subdirectory is valueRef above)
function ExifTool:HandleTag(tagTablePtr, tag, val, parms)
    parms = parms or { }
    local verbose = self.OPTIONS.Verbose
    local pfmt = parms.Format
    local valPt = val   -- (`defined $val ? \$val : undef`)
    local tagInfo = parms.TagInfo or self:GetTagInfo(tagTablePtr, tag, valPt, pfmt, parms.Count)
    local dataPt = parms.DataPt
    local subdir, format, noTagInfo, rational, binVal

    -- get binary data for Condition if necessary
    if not tagInfo and tagInfo ~= nil and dataPt then
        local start = perlTruthy(parms.Start) and parms.Start or 0
        local size = parms.Size
        if size == nil then size = perl.length(dataPt) - start end
        if start + size > perl.length(dataPt) then return nil end
        if size > 1024 then size = 1024 end     -- max 1024 bytes available for the Condition
        local dat = substr(dataPt, start, size)
        tagInfo = self:GetTagInfo(tagTablePtr, tag, dat, pfmt, parms.Count)
    end
    if tagInfo then
        subdir = tagInfo.SubDirectory
    elseif perlTruthy(parms.MakeTagInfo) and (perl.str(parms.MakeTagInfo) == '1' or perlTruthy(verbose) or perlTruthy(self.OPTIONS.Unknown)) then
        if perlTruthy(verbose) and perl.str(parms.MakeTagInfo) == '1' then self:VPrint(0, self.INDENT, '[adding ' .. perl.str(tag) .. "]\n") end
        local name = perl.str(tag)
        name = perl.subst(name, [[([A-Z]) ([A-Z][ A-Z])]], function(c1, c2) return c1 .. '_' .. c2 end, 'g') -- underline between acronyms
        name = perl.subst(name, [[([^A-Za-z])([a-z])]], function(c1, c2) return c1 .. ucfirst(c2) end, 'g')    -- capitalize words
        name = perl.subst(name, [[([a-z])_([A-Z])]], '$1$2', 'g')          -- remove unnecessary underlines
        name = perl.tr(name, '-_a-zA-Z0-9', '', 'dc')               -- remove illegal characters
        if perl.length(name) < 2 or perl.isMatch(name, '^[-0-9]') then name = 'Tag' .. name end
        tagInfo = { Name = ucfirst(name) }
        if perl.str(parms.MakeTagInfo) ~= '1' then tagInfo.Unknown = 1 end
        ExifTool.AddTagToTable(tagTablePtr, tag, tagInfo)
    else
        if not perlTruthy(verbose) then return nil end
        tagInfo = { Name = 'tag ' .. perl.str(tag) }  -- create temporary tagInfo hash
        noTagInfo = 1
    end
    -- read value if not done already (not necessary for subdir)
    if not (val ~= nil or (subdir and not perlTruthy(tagInfo.Writable) and not tagInfo.RawConv)) then
        local start = perlTruthy(parms.Start) and parms.Start or 0
        local dLen = dataPt and perl.length(dataPt) or -1
        local size = parms.Size
        if size == nil then size = (dLen > 0 and dLen or 0) end
        -- read from data in memory if possible
        if start >= 0 and start + size <= dLen then
            format = tagInfo.Format or tagTablePtr.FORMAT
            if not perlTruthy(format) and perlTruthy(pfmt) and formatSize[pfmt] then format = pfmt end
            local ratPt = { }   -- (`\$rational`)
            if not perlTruthy(format) then
                val = substr(dataPt, start, size)
            elseif not tagInfo.ByteOrder then
                val = ExifTool.ReadValue(dataPt, start, format, tagInfo.Count, size, ratPt)
            else
                local oldOrder = ExifTool.SetByteOrder(tagInfo.ByteOrder)
                val = ExifTool.ReadValue(dataPt, start, format, tagInfo.Count, size, ratPt)
                ExifTool.SetByteOrder(oldOrder)
            end
            rational = ratPt.rat
            if perlTruthy(self.OPTIONS.SaveBin) then binVal = substr(dataPt, start, size) end
        else
            self:Warn('Error extracting value for ' .. tagInfo.Name)
            return nil
        end
    end
    -- do verbose print if necessary
    if perlTruthy(verbose) then
        if noTagInfo then tagInfo = nil end
        local p = { }   -- (a copy: the caller's table stays as it was)
        for k, v in pairs(parms) do p[k] = v end
        parms = p
        parms.Value = val
        if rational ~= nil then parms.Value = perl.str(parms.Value) .. ' (' .. rational .. ')' end
        parms.Table = tagTablePtr
        if perlTruthy(format) then
            local count = perl.int((perlTruthy(parms.Size) and parms.Size or 0) / (formatSize[format] or 1))
            parms.Format = format .. '[' .. count .. ']'
        end
        self:VerboseInfo(tag, tagInfo, parms)
    end
    if tagInfo then
        if subdir then
            if tagInfo.MakerNotes and perlTruthy(self.OPTIONS.FastScan) and perl.num(self.OPTIONS.FastScan) > 1 then
                return nil  -- don't process maker note directories when FastScan > 1
            end
            local subdirStart = parms.Start
            local subdirLen = parms.Size
            if tagInfo.RawConv and not perlTruthy(tagInfo.Writable) then
                local conv = tagInfo.RawConv
                local oldWarn = perl.SIG.__WARN__     -- (local $SIG{'__WARN__'})
                perl.SIG.__WARN__ = ExifTool.SetWarning
                ExifTool.evalWarning = nil
                -- NOTE: RawConv is evaluated in Writer.pl and twice in ExifTool.pm
                --### eval RawConv ($self, $val, $tag, $tagInfo, $priority, @grps)
                val = evalRawConv(conv, self, val, tag, nil, tagInfo)
                perl.SIG.__WARN__ = oldWarn
                if perlTruthy(ExifTool.evalWarning) then self:Warn('RawConv ' .. perl.str(tag) .. ': ' .. ExifTool.CleanWarning()) end
                if val == nil then return nil end
                dataPt = valueRef(val)
                subdirStart = 0
                subdirLen = valueLength(dataPt)
            elseif not dataPt then
                dataPt = valueRef(val)
            end
            if perlTruthy(subdir.Start) then
                local valuePtr = 0
                --### eval Start ($valuePtr)
                local off = subdir.Start
                if type(off) == 'function' then off = off(self, val, valuePtr) end
                subdirStart = (subdirStart or 0) + off
                subdirLen = (subdirLen or 0) - off
            end
            -- process subdirectory information
            local dirInfo = {
                DirName  = subdir.DirName or tagInfo.Name,
                DataPt   = dataPt,
                DataLen  = valueLength(dataPt),
                DataPos  = parms.DataPos,
                DirStart = subdirStart,
                DirLen   = subdirLen,
                DirID    = tag,
                Parent   = parms.Parent,
                Base     = parms.Base,
                Multi    = subdir.Multi,
                TagInfo  = tagInfo,
                IgnoreProp = subdir.IgnoreProp,
                RAF      = parms.RAF,
            }
            local oldOrder = ExifTool.GetByteOrder()
            if subdir.ByteOrder then
                if subdir.ByteOrder == 'Unknown' then
                    if (subdirStart or 0) + 2 <= (subdirLen or 0) then
                        -- attempt to determine the byte ordering of an IFD-style subdirectory
                        local num = ExifTool.Get16u(dataPt, subdirStart)
                        if num & 0xff00 ~= 0 and (num >> 8) > (num & 0xff) then ExifTool.ToggleByteOrder() end
                    end
                else
                    ExifTool.SetByteOrder(subdir.ByteOrder)
                end
            end
            local subTablePtr = ExifTool.GetTagTable(subdir.TagTable) or tagTablePtr
            self:ProcessDirectory(dirInfo, subTablePtr, subdir.ProcessProc or parms.ProcessProc)
            ExifTool.SetByteOrder(oldOrder)
            -- return now unless directory is writable as a block
            if not perlTruthy(tagInfo.Writable) then return nil end
        end
        local key = self:FoundTag(tagInfo, val)
        if key ~= nil then
            -- save original components of rational numbers and original binary value
            if rational ~= nil then self.TAG_EXTRA[key].Rational = rational end
            if binVal ~= nil then self.TAG_EXTRA[key].BinVal = binVal end
        end
        return key
    end
    return nil
end

--------------------------------------------------------------------------------
-- Add tag to hash of extracted information
-- Inputs: 0) ExifTool object reference
--         1) reference to tagInfo hash or tag name for Extra tag
--         2) data value (or reference to require hash if Composite)
--         3) optional family 0 group, 4) optional family 1 group
-- Returns: tag key or undef if no value
-- (port: @grps is the 0-based table of the group arguments.  A RawConv
--  is a function, upstream's CODE ref and eval'd string alike, called as
--  conv(self, $val, $tag, nil, $tagInfo); a Composite RawConv takes @val as
--  its value argument and upstream's $val, the hash of tag keys, after $tag,
--  and returning that @val table is returning $val.  It sets the groups as
--  upstream's CODE ref does, through $$self{grps})
function ExifTool:FoundTag(tagInfo, value, ...)
    local tag, noListDel, tbl
    local grps = { [0] = (...), select(2, ...) }
    local options = self.OPTIONS

    if type(tagInfo) == 'table' then
        tag = tagInfo.Name
        if not perlTruthy(tag) then perl.warn("No tag name\n") return nil end
        tbl = tagInfo.Table
    else
        tag = tagInfo
        -- look for tag in Extra
        tbl = ExifTool.GetTagTable('lexiftool.ExifTool.Extra')
        tagInfo = self:GetTagInfo(tbl, tag)
        -- make temporary hash if tag doesn't exist in Extra
        -- (not advised to do this since the tag won't show in list)
        if not tagInfo then tagInfo = { Name = tag, Groups = allGroupsExifTool } end
        if perlTruthy(options.Verbose) then self:VerboseInfo(nil, tagInfo, { Value = value }) end
    end
    -- get tag priority
    local priority = tagInfo.Priority
    if priority == nil then
        priority = tbl and tbl.PRIORITY
        if priority == nil and perlTruthy(tagInfo.Avoid) then priority = 0 end
    end
    if not --[[truthy]](grps[0] ~= nil and grps[0] ~= '' and grps[0] ~= '0') then grps[0] = self.SET_GROUP0 end
    if not --[[truthy]](grps[1] ~= nil and grps[1] ~= '' and grps[1] ~= '0') then grps[1] = self.SET_GROUP1 end
    if options.IgnoreGroups then
        for f = 0, 1 do
            local g = grps[f]
            if not perlTruthy(g) then g = (tagInfo.Groups or { })[f] end
            if not perlTruthy(g) then g = ((tagInfo.Table or { }).GROUPS or { })[f] end
            g = lc(g)
            if options.IgnoreGroups[g] or options.IgnoreGroups[f .. g] then return nil end
        end
    end
    local valueHash = self.VALUE

    if tagInfo.RawConv then
        -- initialize @val for use in Composite RawConv expressions
        local val_a
        if perl.ref(value) == 'HASH' and tagInfo.IsComposite then
            val_a = { }
            for n in pairs(value) do val_a[n] = valueHash[value[n]] end
        end
        local conv = tagInfo.RawConv
        local oldWarn = perl.SIG.__WARN__     -- (local $SIG{'__WARN__'})
        perl.SIG.__WARN__ = ExifTool.SetWarning
        ExifTool.evalWarning = nil
        do
            local val = value   -- do this so eval can use $val
            -- NOTE: RawConv is also evaluated in Writer.pl
            --### eval RawConv ($self, $val, $tag, $tagInfo, $priority, @grps)
            if val_a then
                value = evalRawConv(conv, self, val_a, tag, val, tagInfo)
                if value == val_a then
                    value = val
                elseif value == false then
                    value = nil
                end
            else
                value = evalRawConv(conv, self, val, tag, nil, tagInfo)
            end
            if self.grps then grps = self.grps self.grps = nil end
        end
        if perlTruthy(ExifTool.evalWarning) then
            self:Warn('RawConv ' .. tag .. ': ' .. ExifTool.CleanWarning())
        end
        perl.SIG.__WARN__ = oldWarn
        if value == nil then return nil end
    end
    -- ignore specified tags (AFTER doing RawConv if necessary!)
    if options.IgnoreTags then
        if options.IgnoreTags.all then
            if not (self.REQ_TAG_LOOKUP or { })[lc(tag)] then return nil end
        else
            if options.IgnoreTags[lc(tag)] then return nil end
        end
    end
    -- handle duplicate tag names
    if valueHash[tag] ~= nil then
        -- add to list if there is an active list for this tag
        if self.LIST_TAGS[tagInfo] then
            tag = self.LIST_TAGS[tagInfo] -- use key from previous list tag
            if self.NO_LIST ~= nil then
                -- accumulate list in TAG_EXTRA "NoList" element
                if not self.TAG_EXTRA[tag] then self.TAG_EXTRA[tag] = { } end
                if self.TAG_EXTRA[tag].NoList ~= nil then
                    perl.push(self.TAG_EXTRA[tag].NoList, value)
                else
                    self.TAG_EXTRA[tag].NoList = { valueHash[tag], value }
                end
                noListDel = 1 -- set flag to delete this tag if re-listed
            else
                if perl.ref(valueHash[tag]) ~= 'ARRAY' then
                    valueHash[tag] = { valueHash[tag] }
                end
                perl.push(valueHash[tag], value)
                return tag -- return without creating a new entry
            end
        end
        -- get next available tag key
        local nextInd = (self.DUPL_TAG[tag] or 0) + 1
        self.DUPL_TAG[tag] = nextInd
        local nextTag = tag .. ' (' .. nextInd .. ')'
--
-- take tag with highest priority
--
        -- promote existing 0-priority tag so it takes precedence over a new 0-tag
        -- (unless old tag was a sub-document and new tag isn't.  Also, never override
        --  a Warning tag because they may be added by ValueConv, which could be confusing)
        local oldPriority = self.PRIORITY[tag]
        if not perlTruthy(oldPriority) then
            if perlTruthy(self.DOC_NUM) or tag == 'Warning' or not perlTruthy((self.TAG_EXTRA[tag] or { }).G3) then
                oldPriority = 1
            else
                oldPriority = 0 -- don't promote sub-document tag over main document
            end
        end
        -- set priority for this tag
        if priority ~= nil then
            -- increase 0-priority tags if this is the priority directory
            if not perlTruthy(priority) and perlTruthy(self.DIR_NAME) and
                                 perl.str(self.DIR_NAME) == perl.str(self.PRIORITY_DIR) then
                priority = 1
            end
        elseif self.LOW_PRIORITY_DIR['*'] or
            (perlTruthy(self.DIR_NAME) and self.LOW_PRIORITY_DIR[self.DIR_NAME])
        then
            priority = 0 -- default is 0 for a LOW_PRIORITY_DIR
        else
            priority = 1 -- the normal default
        end
        if priority >= oldPriority and (not perlTruthy(self.DOC_NUM) or (perlTruthy((self.TAG_EXTRA[tag] or { }).G3) and
             perl.str(self.DOC_NUM) == perl.str(self.TAG_EXTRA[tag].G3))) and not noListDel
        then
            -- move existing tag out of the way since this tag is higher priority
            -- (NOTE: any new members added here must also be added to DeleteTag())
            self.PRIORITY[nextTag] = self.PRIORITY[tag]
            valueHash[nextTag] = valueHash[tag]
            tagCaseInsert(valueHash, nextTag)
            self.FILE_ORDER[nextTag] = self.FILE_ORDER[tag]
            local oldInfo = self.TAG_INFO[tag]
            self.TAG_INFO[nextTag] = oldInfo
            self.TAG_EXTRA[nextTag] = self.TAG_EXTRA[tag]
            self.TAG_EXTRA[tag] = { }
            self.BOTH[tag] = nil
            -- update tag key for list if necessary
            if self.LIST_TAGS[oldInfo] then self.LIST_TAGS[oldInfo] = nextTag end
            -- update this key if used in a Composite tag
            if self.COMP_KEYS[tag] then
                for _, ref in ipairs(self.COMP_KEYS[tag]) do ref[1][ref[2]] = nextTag end
                self.COMP_KEYS[nextTag] = self.COMP_KEYS[tag]
                self.COMP_KEYS[tag] = nil
            end
        else
            tag = nextTag -- don't override the existing tag
        end
        self.PRIORITY[tag] = priority
        if noListDel then
            if not self.TAG_EXTRA[tag] then self.TAG_EXTRA[tag] = { } end
            self.TAG_EXTRA[tag].NoListDel = 1
        end
    elseif perlTruthy(priority) then
        -- set tag priority (only if exists and is non-zero)
        self.PRIORITY[tag] = priority
    end

    -- save the raw value, file order, tagInfo ref, group1 name,
    -- and tag key for lists if necessary
    valueHash[tag] = value
    tagCaseInsert(valueHash, tag)
    self.NUM_FOUND = (self.NUM_FOUND or 0) + 1   -- (++ on undef is 1)
    self.FILE_ORDER[tag] = self.NUM_FOUND
    self.TAG_INFO[tag] = tagInfo
    if not self.TAG_EXTRA[tag] then self.TAG_EXTRA[tag] = { } end
    -- set dynamic groups 0, 1 and 3 if necessary
    if perlTruthy(grps[0]) then self.TAG_EXTRA[tag].G0 = grps[0] end
    if perlTruthy(grps[1]) then self.TAG_EXTRA[tag].G1 = grps[1] end
    if perlTruthy(self.DOC_NUM) then
        self.TAG_EXTRA[tag].G3 = self.DOC_NUM
        self.HAS_DOC[self.DOC_NUM] = 1
        local docTop = perl.matches(perl.str(self.DOC_NUM), [[^(\d+)]])
        if docTop then
            -- keep track of maximum 1st-level sub-document number
            -- (port: $1 is stored as its number, which Perl does not tell
            --  apart from the string; Lua compares two strings as strings)
            if perl.num(self.DOC_COUNT, '>=') < perl.num(docTop, '>=') then self.DOC_COUNT = perl.num(docTop) end
        end
    end
    -- save path if requested
    if perlTruthy(options.SavePath) then self.TAG_EXTRA[tag].G5 = self:MetadataPath() end

    -- remember this tagInfo if we will be accumulating values in a list
    -- (but don't override earlier list if this may be deleted by NoListDel flag)
    if perlTruthy(tagInfo.List) and not perlTruthy(self.NO_LIST) and not noListDel then
        self.LIST_TAGS[tagInfo] = tag
    end

    -- validate tag if requested (but only for simple values -- could result
    -- in infinite recursion if called for a Composite tag (HASH ref value)
    -- because FoundTag is called in the middle of building Composite tags
    if perlTruthy(options.Validate) and perl.ref(value) == '' then
        require('lexiftool.Validate').ValidateRaw(self, tag, value)
    end

    return tag
end
--------------------------------------------------------------------------------
-- Make current directory the priority directory if not set already
-- Inputs: 0) ExifTool object reference
function ExifTool:SetPriorityDir()
    if not perlTruthy(self.PRIORITY_DIR) then self.PRIORITY_DIR = self.DIR_NAME end
end

--------------------------------------------------------------------------------
-- Set family 0 or 1 group name specific to this tag instance
-- Inputs: 0) ExifTool ref, 1) tag key, 2) group name, 3) family (default 1)
function ExifTool:SetGroup(tagKey, extra, fam)
    local key = fam and ('G' .. fam) or 'G1'
    if not self.TAG_EXTRA[tagKey] then self.TAG_EXTRA[tagKey] = {} end
    self.TAG_EXTRA[tagKey][key] = extra
end

--------------------------------------------------------------------------------
-- Delete specified tag
-- Inputs: 0) ExifTool object ref, 1) tag key
function ExifTool:DeleteTag(tag)
    self.VALUE[tag] = nil
    tagCaseForget(self.VALUE)
    self.FILE_ORDER[tag] = nil
    self.TAG_INFO[tag] = nil
    self.TAG_EXTRA[tag] = nil
    self.PRIORITY[tag] = nil
    self.BOTH[tag] = nil
end

-- (port helper for GetValue's `my ($match) = grep /^$tag$/i, keys %$rawValue`:
--  the first key in perl.keys order that equals tag but for case -- the
--  smallest matching key in Perl's string order.  Composite values look up
--  every missing Desire'd tag this way, so a scan of all keys per lookup
--  was quadratic; instead an index per value hash, lower-cased key -> that
--  smallest key, built on first use and kept in step: FoundTag announces a
--  new key through tagCaseInsert, DeleteTag drops the index through
--  tagCaseForget, a new hash starts without one.  The index lives in a
--  weak-keyed table, so it goes with its hash)
local tagCaseIndex = setmetatable({ }, { __mode = 'k' })
function grepTagCase(rawValue, tag)
    local index = tagCaseIndex[rawValue]
    if index == nil then
        index = { }
        for k in pairs(rawValue) do
            local lcKey = lc(k)
            local m = index[lcKey]
            if m == nil or perl.lt(k, m) then index[lcKey] = k end
        end
        tagCaseIndex[rawValue] = index
    end
    return index[lc(tag)]
end
function tagCaseInsert(rawValue, key)
    local index = tagCaseIndex[rawValue]
    if index == nil then return end
    local lcKey = lc(key)
    local m = index[lcKey]
    if m == nil or perl.lt(key, m) then index[lcKey] = key end
end
function tagCaseForget(rawValue)
    tagCaseIndex[rawValue] = nil
end

-- (port helper for GetValue's `ref $conv eq 'ARRAY'`: Perl tells a list of
--  conversions from a lookup hash by the reference type, both are Lua
--  tables; a list has a table, a function or `false` (upstream undef) as
--  its first element, while a lookup hash maps its keys to strings or
--  numbers only)
function isConvList(conv)
    if type(conv) ~= 'table' then return false end
    local first = conv[1]
    return first == false or type(first) == 'table' or type(first) == 'function'
end

--------------------------------------------------------------------------------
-- Escape all elements of a value
-- Inputs: 0) value, 1) escape proc
-- Returns: escaped value
-- (port: upstream escapes $_[0] in place; a Lua string cannot be changed in
--  place, so the escaped value is returned, and lists and structures are
--  copied rather than modified -- upstream's in-place edit can reach the
--  stored raw value, which this port's BOTH cache and VALUE hash must not
--  see escaped.  The _ordered_keys_ list of a structure holds field names,
--  not values.)
function ExifTool.DoEscape(val, escapeProc)
    local copy
    local ref = type(val) == 'table' and perl.ref(val) or ''
    if ref == '' then
        if type(val) == 'number' then val = ExifTool.NumStr(val) end
        val = escapeProc(val)
    elseif ref == 'ARRAY' then
        copy = { }
        for k, v in ipairs(val) do
            copy[k] = ExifTool.DoEscape(v, escapeProc)
        end
        val = copy
    elseif ref == 'HASH' then
        copy = { }
        for key, v in pairs(val) do
            copy[key] = key == '_ordered_keys_' and v or ExifTool.DoEscape(v, escapeProc)
        end
        val = copy
    end
    return val
end

--------------------------------------------------------------------------------
-- Set the FileType and MIMEType tags
-- Inputs: 0) ExifTool object reference
--         1) Optional file type (uses FILE_TYPE if not specified)
--         2) Optional MIME type (uses our lookup if not specified)
--         3) Optional recommended extension (converted to lower case; uses FileType if undef)
-- Notes:  Will NOT set file type twice (subsequent calls ignored)
-- (port: the MIME type argument is `mime`, as %mimeType is the local mimeType)
function ExifTool:SetFileType(fileType, mime, normExt)
    -- use only the first FileType set if called again for the main document
    if not (perlTruthy(self.FileType) and not perlTruthy(self.DOC_NUM)) then
        local baseType = self.FILE_TYPE
        local ext = self.FILE_EXT
        if not perlTruthy(fileType) then fileType = baseType end
        -- handle sub-types which are identified by extension
        if ext ~= nil and ext ~= fileType and not perlTruthy(self.DOC_NUM) then
            local f, e = fileTypeLookup[fileType], fileTypeLookup[ext]
            if type(f) == 'table' and type(e) == 'table' and f[1] == e[1] then
                -- make sure $fileType was a root type and not another sub-type
                if f[1] == fileType or not fileTypeLookup[f[1]] then fileType = ext end
            end
        end
        if not perlTruthy(mime) then mime = mimeType[fileType] end
        -- use base file type if necessary (except if 'TIFF', which is a special case)
        if not (perlTruthy(mime) or baseType == 'TIFF') then mime = mimeType[baseType] end
        if normExt == nil then
            normExt = fileTypeExt[fileType]
            if normExt == nil then normExt = fileType end
        end
        -- ($$self{FileType} is the file type of the main document)
        if not perlTruthy(self.DOC_NUM) then self.FileType = fileType end
        self:FoundTag('FileType', fileType)
        self:FoundTag('FileTypeExtension', uc(normExt))
        self:FoundTag('MIMEType', perlTruthy(mime) and mime or 'application/unknown')
    end
end

--------------------------------------------------------------------------------
-- Override the FileType and MIMEType tags
-- Inputs: 0) ExifTool object ref, 1) file type, 2) MIME type, 3) normal extension (lower case)
-- Notes:  does nothing if FileType was not previously defined (ie. when writing)
function ExifTool:OverrideFileType(fileType, mime, normExt)
    if self.VALUE.FileType == nil or fileType == self.VALUE.FileType then return end
    self.FileType = fileType
    self.VALUE.FileType = fileType
    if not normExt then
        normExt = fileTypeExt[fileType] or fileType
    end
    self.VALUE.FileTypeExtension = uc(normExt)  -- ExifTool.pm:9733
    mime = mime or mimeType[fileType]
    if mime then self.VALUE.MIMEType = mime end
    if perlTruthy(self.OPTIONS.Verbose) then
        self:VPrint(0, self.INDENT .. 'FileType [override] = ' .. fileType .. '\n')
        self:VPrint(0, self.INDENT .. 'FileTypeExtension [override] = ' .. self.VALUE.FileTypeExtension .. '\n')
        if mime then self:VPrint(0, self.INDENT .. 'MIMEType [override] = ' .. mime .. '\n') end
    end
end

--------------------------------------------------------------------------------
-- Modify the value of the MIMEType tag
-- Inputs: 0) ExifTool object reference, 1) file or MIME type
-- Notes: combines existing type with new type: ie) a/b + c/d => c/b-d
function ExifTool:ModifyMimeType(mime)
    if not mime:find('/', 1, true) then
        mime = mimeType[mime]
        if not mime then return end
    end
    local old = self.VALUE.MIMEType
    if old then
        local _, b = old:match('^([^/]*)/(.*)$')
        local c, d = mime:match('^([^/]*)/(.*)$')
        d = (d:gsub('^x%-', ''))
        self.VALUE.MIMEType = c .. '/' .. b .. '-' .. d
        self:VPrint(0, '  Modified MIMEType = ' .. c .. '/' .. b .. '-' .. d .. '\n')
    else
        self:FoundTag('MIMEType', mime)
    end
end

--------------------------------------------------------------------------------
-- Print verbose output
-- Inputs: 0) ExifTool ref, 1) verbose level (prints if level > this), 2-N) print args
function ExifTool.VPrint(self, level, ...)
    if perlTruthy(self.OPTIONS.Verbose) and perl.num(self.OPTIONS.Verbose) > level then
        local out = self.OPTIONS.TextOut or io.stdout
        local args = { ... }
        print(out, table.concat(args))
        if not perl.str(args[#args] or ''):match('\n$') then print(out, '\n') end
    end
end

--------------------------------------------------------------------------------
-- Print verbose value while writing
-- (upstream AUTOLOADs it from Writer.pl; the body is in Writer.lua)
function ExifTool.VerboseValue(self, str, val, xtra)
    return ExifTool.DoAutoLoad('Image::ExifTool::VerboseValue', self, str, val, xtra)
end

--------------------------------------------------------------------------------
-- Pack Unicode numbers into UTF8 string
-- (upstream AUTOLOADs it from Writer.pl; the body is in Writer.lua)
function ExifTool.PackUTF8(...)
    return ExifTool.DoAutoLoad('Image::ExifTool::PackUTF8', ...)
end

--------------------------------------------------------------------------------
-- Print verbose directory information
-- Inputs: 0) ExifTool object reference, 1) directory name or dirInfo ref
--         2) number of entries in directory (or 0 if unknown)
--         3) optional size of directory in bytes, 4) optional byte order for -v3 output
function ExifTool:VerboseDir(name, entries, size, byteOrder)
    if not perlTruthy(self.OPTIONS.Verbose) then return end
    if size == nil and type(name) == 'table' then
        size = name.DirLen
        name = name.Name or name.DirName
    end
    local indent = substr(self.INDENT, 0, -2)
    local out = self.OPTIONS.TextOut or io.stdout
    local str = (perlTruthy(entries) or (entries ~= nil and not perlTruthy(size))) and (' with ' .. entries .. ' entries') or ''
    if perlTruthy(size) then str = str .. ', ' .. size .. ' bytes' end
    if byteOrder and perl.num(self.OPTIONS.Verbose) > 2 then
        str = str .. ', ' .. (ExifTool.GetByteOrder() == 'II' and 'Little-endian' or 'Big-endian')
    end
    print(out, indent .. '+ [' .. name .. ' directory' .. str .. ']\n')
end

--------------------------------------------------------------------------------
-- Dump data in hex and ASCII to console
-- (upstream AUTOLOADs it from Writer.pl; the body is in Writer.lua)
function ExifTool.HexDump(dataPt, len, opts)
    return ExifTool.DoAutoLoad('Image::ExifTool::HexDump', dataPt, len, opts)
end

--------------------------------------------------------------------------------
-- Verbose dump
-- Inputs: 0) ExifTool ref, 1) data ref, 2-N) HexDump options
function ExifTool:VerboseDump(dataPt, ...)
    local verbose = self.OPTIONS.Verbose
    if perlTruthy(verbose) and perl.num(verbose) > 2 then
        local opts = { Prefix = self.INDENT, Out = self.OPTIONS.TextOut or io.stdout }
        if perl.num(verbose) < 4 then opts.MaxLen = 96
        elseif perl.num(verbose) < 5 then opts.MaxLen = 2048 end
        local extra = { ... }
        if extra[1] and type(extra[1]) == 'table' then
            for k, v in pairs(extra[1]) do opts[k] = v end
        end
        ExifTool.HexDump(dataPt, nil, opts)
    end
end

--------------------------------------------------------------------------------
-- Print data in hex
-- Inputs: 0) data
-- Returns: hex string
-- (this is a convenience function for use in debugging PrintConv statements)
function ExifTool.PrintHex(val)
    return perl.join(' ', { perl.unpack(string.rep('H2', perl.length(val)), val) })
end

--------------------------------------------------------------------------------
-- Extract binary data from file
-- 0) ExifTool object reference, 1) offset, 2) length, 3) tag name if conditional
-- Returns: binary data, or undef on error
-- Notes: Returns "Binary data #### bytes" instead of data unless tag is
--        specifically requested or the Binary option is set
function ExifTool.ExtractBinary(self, offset, length, tag)
    local isPreview
    if tag then
        if tag == 'PreviewImage' then
            -- save PreviewImage start/length in case we want to dump trailer
            self.PreviewImageStart = offset
            self.PreviewImageLength = length
            isPreview = 1
        end
        local lcTag = lc(tag)
        local options = self.OPTIONS
        if (not perlTruthy(options.Binary) or (self.EXCL_TAG_LOOKUP and self.EXCL_TAG_LOOKUP[lcTag])) and
            not perlTruthy(options.Verbose) and not perlTruthy(options.Validate) and
            not (self.REQ_TAG_LOOKUP and self.REQ_TAG_LOOKUP[lcTag]) then
            return 'Binary data ' .. perl.str(length) .. ' bytes'
        end
    end
    local raf = self.RAF
    if raf and raf:Seek(offset, 0) then
        local n, data = raf:Read(length)
        if n == perl.num(length, '==') then return data end
    end
    -- (fall through to the error path below)
    if isPreview and not self.BuildingComposite then
        self.PreviewError = 1
    else
        -- (upstream passes $isPreview as the minor flag: a failed preview
        --  read is a [minor] warning, any other failed read is not)
        self:Warn('Error reading ' .. (tag or 'binary data') .. ' from file', isPreview)
    end
    return nil
end

--------------------------------------------------------------------------------
-- Process binary data
-- Inputs: 0) ExifTool object ref, 1) directory information ref, 2) tag table ref
-- Returns: 1 on success
-- Notes: dirInfo may contain VarFormatData (reference to empty list) to return
--        details about any variable-length-format tags in the table (used when writing)
-- (Lua: a Format count expression stays the Perl string and runs through
--  perl.eval; Hook is function(self, format, varSize, size, dataPt, pos)
--  returning the change of $varSize and optionally the new $format;
--  IsOffset is function(et, val) or '$val'; SubDirectory Base is
--  function(self, val, start), and a Start containing `$` is
--  function(self, val, dirStart))
function ExifTool.ProcessBinaryData(self, dirInfo, tagTablePtr)
    local dataPt = dirInfo.DataPt
    local dataLen = perl.length(dataPt)
    local dirStart = perlTruthy(dirInfo.DirStart) and dirInfo.DirStart or 0
    local maxLen = dataLen - dirStart
    local size = dirInfo.DirLen
    local base = perlTruthy(dirInfo.Base) and dirInfo.Base or 0
    local verbose = self.OPTIONS.Verbose
    local unknown = self.OPTIONS.Unknown
    local dataPos = perlTruthy(dirInfo.DataPos) and dirInfo.DataPos or 0

    if size == nil or size > maxLen then size = maxLen end
    -- get default format ('int8u' unless specified)
    local defaultFormat = tagTablePtr.FORMAT or 'int8u'
    local increment = formatSize[defaultFormat]
    if not increment then
        perl.warn('Unknown format ' .. defaultFormat .. "\n")
        defaultFormat = 'int8u'
        increment = formatSize[defaultFormat]
    end
    -- prepare list of tag numbers to extract
    local tags, topIndex, binVal
    if perl.num(unknown) > 1 and tagTablePtr.FIRST_ENTRY ~= nil then
        -- don't create a stupid number of tags if data is huge
        local sizeLimit = size < 65536 and size or 65536
        -- scan through entire binary table
        topIndex = perl.int(sizeLimit/increment)
        tags = { }
        for i = tagTablePtr.FIRST_ENTRY, topIndex - 1 do perl.push(tags, i) end
        -- add in floating point tag ID's if they exist
        local ftags = perl.grep([[\.]], ExifTool.TagTableKeys(tagTablePtr))
        if #ftags > 0 then
            for _, k in ipairs(ftags) do perl.push(tags, k) end
            tags = perl.sort(tags, function(a, b) return perl.num(a) < perl.num(b) and -1 or (perl.num(a) > perl.num(b) and 1 or 0) end)
        end
    elseif dirInfo.DataMember then
        tags = { table.unpack(dirInfo.DataMember) }
        verbose = 0     -- no verbose output of extracted values when writing
    elseif dirInfo.MixedTags then
        -- process sorted integer-ID tags only
        tags = perl.sort(perl.grep([[^\d+$]], ExifTool.TagTableKeys(tagTablePtr)),
            function(a, b) return a < b and -1 or (a > b and 1 or 0) end)
    else
        -- extract known tags in numerical order
        tags = perl.sort(ExifTool.TagTableKeys(tagTablePtr), function(a, b)
            a = a < 0 and a + 1e9 or a
            b = b < 0 and b + 1e9 or b
            return a < b and -1 or (a > b and 1 or 0)
        end)
    end
    if perlTruthy(verbose) then self:VerboseDir('BinaryData', nil, size, ExifTool.GetByteOrder()) end
    -- avoid creating unknown tags for tags that fail condition if Unknown is 1
    if perl.num(unknown) < 2 then self.NO_UNKNOWN = 1 end
    local val_h = { }   -- (%val, beside $val)
    local nextIndex = 0
    local varSize = 0
    for _, index in ipairs(tags) do
        local tagInfo, val, saveNextIndex, len, mask, wasVar, rational, offAdj
        if tagTablePtr[index] then
            tagInfo = self:GetTagInfo(tagTablePtr, index)
            if not tagInfo then
                if tagInfo == nil then goto next end
                -- $entry = offset of value relative to directory start (or ignore if negative)
                local entry = perl.int(index) * increment + varSize
                if entry < 0 then
                    entry = entry + size
                    if entry < 0 then goto next end
                end
                if entry >= size then goto next end
                local more = size - entry
                if more > 128 then more = 128 end
                local v = substr(dataPt, entry+dirStart, more)
                tagInfo = self:GetTagInfo(tagTablePtr, index, v)
                if not tagInfo then goto next end
            end
            if tagInfo.Unknown and
                   (tagInfo.Unknown > perl.num(unknown) or index < nextIndex) then goto next end
        elseif topIndex and tagTablePtr[index - topIndex] then
            tagInfo = self:GetTagInfo(tagTablePtr, index - topIndex)
            if not tagInfo then goto next end
        else
            -- don't generate unknown tags in binary tables unless Unknown > 1
            if perl.num(unknown) <= 1 then goto next end
            if index < nextIndex then goto next end     -- skip if data already used
            tagInfo = self:GetTagInfo(tagTablePtr, index)
            if not tagInfo then goto next end
            tagInfo.Unknown = 2    -- set unknown to 2 for binary unknowns
        end
        -- get relative offset of this entry
        local entry = perl.int(index) * increment + varSize
        -- allow negative indices to represent bytes relative to end
        if entry < 0 then
            entry = entry + size
            if entry < 0 then goto next end
        end
        local more = size - entry
        if more <= 0 then break end     -- all done if we have reached the end of data
        local count = 1
        local format = tagInfo.Format
        if not perlTruthy(format) then
            format = defaultFormat
        elseif format == 'string' then
            -- string with no specified count runs to end of block
            count = more
        elseif format == 'pstring' then
            format = 'string'
            count = ExifTool.Get8u(dataPt, entry+dirStart)
            entry = entry + 1
            more = more - 1
        elseif not formatSize[format] then
            local fmt, cnt = perl.matches(format, [=[(.*)\[(.*)\]]=])
            if fmt ~= nil then
                -- handle format count field
                format = fmt
                count = cnt
                -- evaluate count to allow count to be based on previous values
                --### eval Format size (%val, $size, $varSize, $self)
                local ok, res = pcall(perl.eval, count, { val = val_h, size = size, varSize = varSize, self = self })
                if not ok then
                    if not perl.isDie(res) then error(res, 0) end
                    perl.warn('Format ' .. tagInfo.Name .. ': ' .. res.msg)
                    goto next
                end
                count = res
                if perl.num(count, '<') < 0 then goto next end
                -- allow a variable-length value of any format
                -- (note: the next incremental index points to data immediately after
                --  this value, regardless of the size of this value, even if it is zero)
                local n
                format, n = perl.substN(format, [[^var_]], '')
                if n then
                    varSize = varSize + count * (formatSize[format] or 1) - increment
                    wasVar = 1
                    -- save variable size data if required for writing
                    if dirInfo.VarFormatData then
                        perl.push(dirInfo.VarFormatData, { index, varSize, format })
                    end
                    -- don't extract value if large and we wanted it just to get
                    -- the variable-format information when writing
                    if tagInfo.LargeTag and dirInfo.VarFormatData then goto next end
                end
            elseif perl.isMatch(format, [[^var_]]) then
                -- handle variable-length string formats
                format = substr(format, 4)
                local pos = entry + dirStart    -- (pos($$dataPt))
                count = nil
                if format == 'ustring' then
                    local m, e = perl.matches(dataPt, [[(?s)\G(?:..)*?\0\0]], pos)
                    if m then count = e - (entry+dirStart) end
                    varSize = varSize - 2  -- ($count includes base size of 2 bytes)
                elseif format == 'pstring' then
                    count = ExifTool.Get8u(dataPt, entry+dirStart)
                    entry = entry + 1
                    more = more - 1
                elseif format == 'pstr32' or format == 'ustr32' then
                    if more < 4 then break end
                    count = ExifTool.Get32u(dataPt, entry + dirStart)
                    if format == 'ustr32' then count = count * 2 end
                    entry = entry + 4
                    more = more - 4
                    nextIndex = nextIndex + 4 / increment  -- (increment next index for int32u)
                elseif format == 'int16u' then
                    -- int16u size of binary data to follow
                    if more < 2 then break end
                    count = ExifTool.Get16u(dataPt, entry + dirStart) + 2
                    varSize = varSize - 2  -- ($count includes size word)
                    format = 'undef'
                elseif format == 'ue7' then
                    val, count = loadModule('BPG').Get_ue7(dataPt, entry + dirStart)
                    if val == nil then break end
                    varSize = varSize - 1   -- ($count includes base size of 1 byte)
                else
                    local m, e = perl.matches(dataPt, [[\0]], pos)
                    if m then
                        count = e - (entry+dirStart)
                        varSize = varSize - 1   -- ($count includes base size of 1 byte)
                    end
                end
                if count == nil or count > more then count = more end
                varSize = varSize + count -- shift subsequent indices
                if val == nil then
                    val = substr(dataPt, entry+dirStart, count)
                    if format == 'ustring' or format == 'ustr32' then val = self:Decode(val, 'UTF16') end
                    if format ~= 'undef' then val = perl.subst(val, [[(?s)\0.*]], '') end -- truncate at null
                end
                if perlTruthy(self.OPTIONS.SaveBin) then binVal = substr(dataPt, entry+dirStart, count) end
                wasVar = 1
                -- save variable size data if required for writing
                if dirInfo.VarFormatData then
                    perl.push(dirInfo.VarFormatData, { index, varSize, format })
                end
            end
        end
        -- hook to allow format, etc to be set dynamically
        if tagInfo.Hook ~= nil then
            local oldVarSize = varSize
            local pos = entry + dirStart
            --### eval Hook ($format, $varSize, $size, $dataPt, $pos)
            local delta, newFormat = tagInfo.Hook(self, format, varSize, size, dataPt, pos)
            if delta then varSize = varSize + delta end
            if newFormat then format = newFormat end
            -- save variable size data if required for writing (in case changed by Hook)
            if dirInfo.VarFormatData then
                if wasVar then perl.pop(dirInfo.VarFormatData) end -- remove previous entry for this tag
                perl.push(dirInfo.VarFormatData, { index, varSize, format })
            elseif varSize ~= oldVarSize and perl.num(verbose) > 2 then
                local tmp, sign = varSize, '+'
                if tmp < 0 then tmp = -tmp; sign = '-' end
                offAdj = sprintf(self.INDENT .. '[offsets adjusted by ' .. sign .. '0x%.4x after 0x%.4x ' .. tagInfo.Name .. ']\n', tmp, index)
            end
        end
        if perl.num(unknown) > 1 and not perlTruthy(tagInfo.LookAhead) then
            -- calculate next valid index for unknown tag
            local ni = perl.int(index)
            if not wasVar then ni = ni + ((formatSize[format] or 1) * count) / increment end
            saveNextIndex = nextIndex
            if nextIndex <= ni then nextIndex = ni end
        end
        -- allow large tags to be excluded from extraction
        -- (provides a work-around for some tight memory situations)
        if tagInfo.LargeTag and self.EXCL_TAG_LOOKUP and self.EXCL_TAG_LOOKUP[lc(tagInfo.Name)] then goto next end
        -- read value now if necessary
        if not (val ~= nil and not tagInfo.SubDirectory) then
            local ratPt = { }   -- (`\$rational`)
            val = ExifTool.ReadValue(dataPt, entry+dirStart, format, count, more, ratPt)
            rational = ratPt.rat
            if val == nil then goto next end
            mask = tagInfo.Mask
            if perlTruthy(mask) then val = (val & mask) >> (tagInfo.BitShift or 0) end
        end
        if perlTruthy(verbose) and not perlTruthy(tagInfo.Hidden) then
            if not tagInfo.SubDirectory or perlTruthy(tagInfo.Format) then
                len = count * (formatSize[format] or 1)
                if len > more then len = more end
            else
                len = more
            end
            local extra = perlTruthy(mask) and sprintf(', mask 0x%.2x',mask) or ''
            if index ~= entry then extra = extra .. sprintf(', offset 0x%.4x',entry) end
            self:VerboseInfo(index, tagInfo, {
                Table  = tagTablePtr,
                Value  = val,
                DataPt = dataPt,
                Size   = len,
                Start  = entry+dirStart,
                Addr   = entry+dirStart+base+dataPos,
                Format = format,
                Count  = count,
                Extra  = extra,
            })
        end
        if offAdj then self:VPrint(2, offAdj) end
        -- parse nested BinaryData directories
        if tagInfo.SubDirectory then
            local subdir = tagInfo.SubDirectory
            local subTablePtr = ExifTool.GetTagTable(subdir.TagTable)
            -- use specified subdirectory length if given
            if perlTruthy(tagInfo.Format) and formatSize[format] then
                len = count * formatSize[format]
                if len > more then len = more end
            else
                len = more  -- directory size is all of remaining data
                if subTablePtr.PROCESS_PROC and
                    subTablePtr.PROCESS_PROC == ExifTool.ProcessBinaryData
                then
                    -- the rest of the data will be printed in the subdirectory
                    nextIndex = size / increment
                end
            end
            local subdirBase = base
            if subdir.Base ~= nil then
                --### eval Base ($start,$base)
                local start = entry + dirStart + dataPos
                subdirBase = subdir.Base(self, val, start) + base
            end
            local start = perlTruthy(subdir.Start) and subdir.Start or 0
            local notDup
            if type(start) == 'function' then   -- (a Start containing `$`)
                -- ignore directories with a zero offset (ie. missing Nikon ShotInfo entries)
                if not perlTruthy(val) then goto next end
                --### eval Start ($val, $dirStart)
                start = start(self, val, dirStart)
                if start < dirStart or start > dataLen then goto next end
                len = subdir.DirLen
                if not (perlTruthy(len) and len <= dataLen - start) then len = dataLen - start end
            else
                start = start + dirStart + entry
                notDup = 1
            end
            local subdirInfo = {
                DataPt   = dataPt,
                DataPos  = dataPos,
                DataLen  = dataLen,
                DirStart = start,
                DirLen   = len,
                Base     = subdirBase,
                NotDup   = notDup,
            }
            self.NO_UNKNOWN = nil
            self:ProcessDirectory(subdirInfo, subTablePtr, subdir.ProcessProc)
            if perl.num(unknown) < 2 then self.NO_UNKNOWN = 1 end
            goto next
        end
        if tagInfo.IsOffset and perl.str(tagInfo.IsOffset) ~= '3' then
            local et = self
            --### eval IsOffset ($val, $et)
            local isOffset = tagInfo.IsOffset
            if type(isOffset) == 'function' then
                isOffset = isOffset(et, val)
            elseif isOffset == '$val' then
                isOffset = val
            end
            if perlTruthy(isOffset) then val = val + base + self.BASE end
        end
        val_h[ExifTool.NumStr(index)] = val     -- (a Perl hash key is the string)
        local oldBase
        if perlTruthy(tagInfo.SetBase) then
            oldBase = self.BASE
            self.BASE = self.BASE + base
        end
        local key = self:FoundTag(tagInfo,val)
        if oldBase ~= nil then self.BASE = oldBase end
        if key then
            if rational ~= nil then self.TAG_EXTRA[key].Rational = rational end
            if binVal ~= nil then self.TAG_EXTRA[key].BinVal = binVal end
        else
            -- don't increment nextIndex if we didn't extract a tag
            if saveNextIndex ~= nil then nextIndex = saveNextIndex end
        end
        ::next::
    end
    self.NO_UNKNOWN = nil
    return 1
end

-- (the procs are set here so the JFIF table can reference ProcessBinaryData,
--  which is defined above, and the stand-ins of WriteBinaryData/CheckBinaryData)
ExifTool.JFIF.Main.PROCESS_PROC = ExifTool.ProcessBinaryData
ExifTool.JFIF.Main.WRITE_PROC = ExifTool.WriteBinaryData
ExifTool.JFIF.Main.CHECK_PROC = ExifTool.CheckBinaryData

--..............................................................................
-- (port artifacts for the config file, see doc/configuration.md: a config
--  file for lexiftool is Lua, a chunk that returns a table whose keys are
--  upstream's package variables -- 'UserDefined' (or
--  'Image::ExifTool::UserDefined'), 'Shortcuts', 'Options', 'Lenses',
--  'FileTypes', 'Arguments', 'Geolocation' (or the same names below
--  'Image::ExifTool::UserDefined::'), and 'Image::ExifTool::UserDefined::NAME'
--  for a tag table of the UserDefined package.  Loading it does what the
--  Perl assignments in an .ExifTool_config do: it fills ExifTool.UserDefined
--  (keyed by the port's table names), ExifTool.UserDefinedTables,
--  ExifTool.UserDefinedOptions and ExifTool.UserDefinedArguments, which the
--  ported code reads where upstream reads the package variables)

-- the names below Image::ExifTool::UserDefined:: that are not tag tables
-- (Options and Arguments have their own fields, the others are entries of
--  ExifTool.UserDefinedTables, as Shortcuts.lua reads them)
configVars = { Shortcuts = 1, Lenses = 1, FileTypes = 1, Geolocation = 1 }

-- the port's name of a table named as upstream names it
-- ('Image::ExifTool::Exif::Main' -> 'lexiftool.Exif.Main', and the tables
--  ExifTool.pm itself defines: 'Image::ExifTool::Composite' ->
--  'lexiftool.ExifTool.Composite'); nil for a name outside Image::ExifTool
function configTableName(name)
    local rest = type(name) == 'string' and name:match('^Image::ExifTool::(.+)$')
    if not rest then return nil end
    if not rest:find('::', 1, true) then return 'lexiftool.ExifTool.' .. rest end
    return 'lexiftool.' .. rest:gsub('::', '.')
end

-- (port) The functions Perl code evaluated in package Image::ExifTool sees
-- -- upstream's evals of user expressions (-if, "${TAG;EXPR}", config file
-- conversions) run there: the given funcs, then the package's own subs by
-- name (GetFileType, ConvertFileSize, ...), and by a package-qualified name
-- the subs of Image::ExifTool and of its loaded modules
-- (Image::ExifTool::ConvertFileSize, Image::ExifTool::GPS::ToDMS).  A name
-- in Image::ExifTool that is not there goes to AUTOLOAD, as in Perl
-- (DoAutoLoad: a Writer.pl sub, or "Undefined subroutine").  For perl.eval,
-- which looks the names that are not Perl builtins up in this table.
-- (port) The files Perl code of package Image::ExifTool loaded with `require`
-- that define subs of that package (Shift.pl, Writer.pl, ...), as their port
-- modules: their subs are found by name from then on
evalPackageFiles = { }
-- (port) Perl's require for the code perl.eval runs (its
-- CORE::GLOBAL::require), given the file as Perl names it
-- ('Image/ExifTool/Shift.pl', 'Image/ExifTool/Geolocation.pm' for `require
-- Image::ExifTool::Geolocation`): an Image::ExifTool file loads its port
-- module (a .pl file adds its subs to package Image::ExifTool), a module the
-- perl facade provides (perl.evalRequire) is there; any other one is Perl
-- code lexiftool cannot load
function evalRequire(file)
    if file == 'Image/ExifTool.pm' then return 1 end
    local rest, ext = file:match('^Image/ExifTool/(.+)%.(p[lm])$')
    if rest then
        local name = 'lexiftool.' .. rest:gsub('/', '.')
        local ok, module = pcall(require, name)
        if not ok then
            if not tostring(module):find("module '" .. name .. "' not found", 1, true) then error(module, 0) end
            perl.die("Can't locate " .. file .. ' in @INC at (eval 1) line 1.\n')
        end
        if ext == 'pl' and type(module) == 'table' then
            local known = false
            for _, m in ipairs(evalPackageFiles) do known = known or m == module end
            if not known then evalPackageFiles[#evalPackageFiles + 1] = module end
        end
        return 1
    end
    local pkg = file:gsub('%.pm$', ''):gsub('/', '::')
    if perl.evalRequire(pkg) then return 1 end
    perl.unsupported('require ' .. pkg)
end
function ExifTool.evalFuncs(funcs)
    funcs = funcs or { }
    if rawget(funcs, 'CORE::GLOBAL::require') == nil then funcs['CORE::GLOBAL::require'] = evalRequire end
    return setmetatable(funcs, { __index = function(_, name)
        local pkg, sub = name:match('^(.*)::([A-Za-z_][A-Za-z0-9_]*)$')
        local mod = ExifTool
        if pkg then
            if pkg == 'Image::ExifTool' then
                mod = ExifTool
            elseif pkg:sub(1, 17) == 'Image::ExifTool::' then
                mod = package.loaded['lexiftool.' .. pkg:sub(18):gsub('::', '.')]
            else
                mod = nil
            end
            name = sub
        end
        local func = type(mod) == 'table' and mod[name]
        if type(func) == 'function' then return func end
        if mod == ExifTool then
            for _, m in ipairs(evalPackageFiles) do
                if type(m[name]) == 'function' then return m[name] end
            end
            return function(...) return ExifTool.DoAutoLoad('Image::ExifTool::' .. name, ...) end
        end
        return nil
    end })
end

-- Perl expression strings in a config file's conversions go through the
-- perl.eval subset (doc/differences.md); like upstream's eval in package
-- Image::ExifTool they can call the ExifTool functions (GetFileType, ...)
local evalFuncs = ExifTool.evalFuncs()
-- (a Composite tag's @val/@prt: 0-based tables -> 1-based sequences, with
--  the length as `n`, since a value that is not there leaves a hole)
function evalList(t)
    local list, n = { }, -1
    for k in pairs(t or { }) do
        if math.type(k) == 'integer' and k > n then n = k end
    end
    for i = 0, n do list[i + 1] = t[i] end
    list.n = n + 1
    return list
end
-- (the UUIDs of config Conditions for QuickTime.uuidOfCondition: entered
--  there once QuickTime.lua is loaded, else kept here for it to take over
--  when it loads -- a config file does not load the module, as upstream's
--  does not)
ExifTool.configUUIDs = setmetatable({}, { __mode = 'k' })
local function registerUUID(cond, uuid)
    local QuickTime = package.loaded['lexiftool.QuickTime']
    if type(QuickTime) == 'table' and QuickTime.uuidOfCondition then
        QuickTime.uuidOfCondition[cond] = uuid
    else
        ExifTool.configUUIDs[cond] = uuid
    end
end
-- a conversion given as a Perl expression string, as a function with the
-- port's calling convention for that field
function configConv(code, field, isComposite)
    if isComposite and (field == 'ValueConv' or field == 'PrintConv') then
        -- ($val is $val[0] in a Composite ValueConv string, as upstream's
        --  GetValue sets it; @val, @prt and @raw are the Require'd/Desire'd
        --  values)
        local evalCode = '@val = @lexiftoolVal; @prt = @lexiftoolPrt; @raw = @lexiftoolRaw; ' .. code
        if field == 'ValueConv' then
            return function(self, vals, prts, raws)
                return perl.eval(evalCode, { val = vals[0], self = self, lexiftoolVal = evalList(vals),
                                             lexiftoolPrt = evalList(prts), lexiftoolRaw = evalList(raws) },
                                 evalFuncs)
            end
        end
        return function(self, val, vals, prts, raws)
            return perl.eval(evalCode, { val = val, self = self, lexiftoolVal = evalList(vals),
                                         lexiftoolPrt = evalList(prts), lexiftoolRaw = evalList(raws) },
                             evalFuncs)
        end
    elseif field == 'RawConv' then
        -- (upstream FoundTag evals a RawConv string: `$value = eval $conv;
        --  $@ and $evalWarning = $@` -- a die is a warning, the value undef;
        --  a Composite RawConv sees the values as @val, the tag keys as $val)
        local evalCode = isComposite and '@val = @lexiftoolVal; ' .. code or code
        return function(self, val, tag, valKeys)
            local vars = { val = val, self = self, tag = tag }
            if isComposite then vars.val, vars.lexiftoolVal = valKeys, evalList(val) end
            local ok, res = pcall(perl.eval, evalCode, vars, evalFuncs)
            if ok then return res end
            if not perl.isDie(res) then error(res, 0) end
            ExifTool.evalWarning = res.msg
            return nil
        end
    elseif field == 'RawConvInv' then
        return function(self, val, tagInfo)
            return perl.eval(code, { val = val, self = self, tagInfo = tagInfo }, evalFuncs)
        end
    elseif field == 'ValueConvInv' or field == 'PrintConvInv' then
        return function(self, val, wantGroup)
            return perl.eval(code, { val = val, self = self, wantGroup = wantGroup }, evalFuncs)
        end
    elseif field == 'Condition' then
        -- (GetTagInfo searches the string as upstream does: the function
        --  is marked through ExifTool.valueCondition)
        local cond
        if perl.isMatch(code, [[\$(valPt|format|count)\b]]) then
            -- (upstream's $valPt is a reference to the value: `$$valPt`)
            cond = ExifTool.valueCondition(function(self, val, format, count)
                local valPt = val ~= nil and { ref = 'SCALAR', value = val } or nil
                return perl.eval(code, { self = self, valPt = valPt, format = format, count = count }, evalFuncs)
            end)
        else
            cond = function(self)
                return perl.eval(code, { self = self }, evalFuncs)
            end
        end
        -- (WriteQuickTime gets the UUID of a new 'uuid' atom from the
        --  Condition string:
        --      $prefix = eval qq("$1") if $cond and $cond =~ m{=~\s*\/\^(.*)/};
        --  the same extraction here, its bytes registered for the function)
        local ok, uuid = perl.isMatch(code, [[=~\s*\/\^(.*)/]])
        if ok then
            local evalOk, prefix = pcall(perl.eval, '"' .. uuid .. '"', { }, evalFuncs)
            if evalOk and type(prefix) == 'string' then registerUUID(cond, prefix) end
        end
        return cond
    end
    return function(self, val, tag)
        return perl.eval(code, { val = val, self = self, tag = tag }, evalFuncs)
    end
end
configConvFields = { 'Condition', 'RawConv', 'ValueConv', 'PrintConv', 'RawConvInv',
                           'ValueConvInv', 'PrintConvInv' }
-- prepare a tag information hash of a config file: Perl expression strings
-- become functions, SubDirectory table names the port's names
function configTagInfo(tagInfo, isComposite)
    if type(tagInfo) ~= 'table' then return end
    if type(tagInfo[1]) == 'table' then     -- (a list of conditional tags)
        for _, info in ipairs(tagInfo) do configTagInfo(info, isComposite) end
        return
    end
    for _, field in ipairs(configConvFields) do
        if type(tagInfo[field]) == 'string' then
            tagInfo[field] = configConv(tagInfo[field], field, isComposite)
        end
    end
    local subdir = tagInfo.SubDirectory
    if type(subdir) == 'table' and configTableName(subdir.TagTable) then
        configTableNames[configTableName(subdir.TagTable)] = subdir.TagTable
        subdir.TagTable = configTableName(subdir.TagTable)
    end
    -- (structure fields are tag information hashes too)
    if type(tagInfo.Struct) == 'table' then
        for field, fieldInfo in pairs(tagInfo.Struct) do
            if field ~= 'NAMESPACE' then configTagInfo(fieldInfo) end
        end
    end
end

-- take over the package variables a config file defines
-- (isPerl: from a Perl config file, where a table name outside
--  Image::ExifTool is just an unused hash key, as upstream has it)
function applyConfig(config, file, isPerl)
    for key, val in pairs(config) do
        local name = type(key) == 'string' and (key:match('^Image::ExifTool::UserDefined::(.+)$') or key)
        if key == 'UserDefined' or key == 'Image::ExifTool::UserDefined' then
            local userDefined = { }
            for perlName, tags in pairs(val) do
                local tableName = configTableName(perlName)
                if not tableName then
                    if not isPerl then
                        perl.warn("Bad table name '" .. perl.str(perlName) .. "' in config file " .. file .. "\n")
                    end
                else
                    configTableNames[tableName] = perlName
                    for _, tagInfo in pairs(tags) do
                        configTagInfo(tagInfo, tableName == 'lexiftool.ExifTool.Composite')
                    end
                    userDefined[tableName] = tags
                end
            end
            ExifTool.UserDefined = userDefined
        elseif name == 'Options' then
            ExifTool.UserDefinedOptions = val
        elseif name == 'Arguments' then
            ExifTool.UserDefinedArguments = val
        elseif name and configVars[name] then
            ExifTool.UserDefinedTables[name] = val
            -- (Shortcuts.lua takes them over when it loads, as upstream's)
            if name == 'Shortcuts' and package.loaded['lexiftool.Shortcuts'] then
                package.loaded['lexiftool.Shortcuts'].LoadShortcuts(val)
            end
        elseif name and name ~= key and type(val) == 'table' then
            -- a tag table of the UserDefined package
            -- (a nested package name 'A::b' is the port's 'A.b', as
            --  configTableName names the table)
            for tagID, tagInfo in pairs(val) do
                if not ExifTool.specialTags[tagID] then configTagInfo(tagInfo) end
            end
            ExifTool.UserDefinedTables[(name:gsub('::', '.'))] = val
        elseif type(key) == 'string' and key:match('^Image::ExifTool::.+::.') and type(val) == 'table' then
            -- a new tag table in another package (GetTagTable takes it
            -- when the module does not define a table of that name)
            local tableName = configTableName(key)
            for tagID, tagInfo in pairs(val) do
                if not ExifTool.specialTags[tagID] then configTagInfo(tagInfo) end
            end
            configTableNames[tableName] = key
            ExifTool.UserDefinedPackageTables[tableName] = val
        else
            perl.warn("Unknown entry '" .. perl.str(key) .. "' in config file " .. file .. "\n")
        end
    end
end

-- a config file sees the Lua basics and the lexiftool modules, nothing of
-- os/io (it is trusted code like upstream's, the environment only keeps it
-- from depending on the host program's globals)
function configRequire(name)
    if name == 'lexiftool' or (type(name) == 'string' and name:match('^lexiftool%.')) then
        return require(name)
    end
    error("module '" .. perl.str(name) .. "' is not available in a lexiftool config file", 2)
end
function configEnv()
    local env = { require = configRequire, _VERSION = _VERSION }
    for _, k in ipairs({ 'assert', 'error', 'getmetatable', 'ipairs', 'next', 'pairs', 'pcall',
                         'rawequal', 'rawget', 'rawlen', 'rawset', 'select', 'setmetatable',
                         'tonumber', 'tostring', 'type', 'xpcall' }) do
        env[k] = _G[k]
    end
    for _, lib in ipairs({ 'math', 'string', 'table', 'utf8' }) do
        local copy = { }
        for k, v in pairs(_G[lib]) do copy[k] = v end
        env[lib] = copy
    end
    return env
end

-- is this config file Lua?  (a name ending in .lua, lexiftool's own
-- .lexiftool_config, or a first line "-- lexiftool config"; anything else
-- is an exiftool config file, i.e. Perl)
function isLuaConfig(file, text)
    if file:match('%.lua$') or file:match('[^/\\]*$') == '.lexiftool_config' then return true end
    return text:match('^%-%-[ \t\n\r\f\v]*lexiftool config') ~= nil
end

-- load a Lua config file: errors are warned with file:line, as upstream
-- warns a config file's $@, and the file then defines nothing
-- (the chunk gets a placeholder name that the messages then spell as the
--  file name, since Lua shortens a long chunk name with "...")
function loadLuaConfig(text, file)
    local chunk, err = load(text, '=lexiftool_config', 't', configEnv())
    local ok, config = false, nil
    if chunk then
        ok, config = pcall(chunk)
        if not ok then err = config end
    end
    if not ok then
        err = tostring(err):gsub('lexiftool_config:', (file:gsub('%%', '%%%%')) .. ':')
        perl.warn(err .. "\n")
    elseif type(config) ~= 'table' then
        perl.warn("Config file " .. file .. " did not return a table\n")
    else
        applyConfig(config, file)
    end
end

-- (the directory of the program, upstream's $exeDir; Perl's $0 is Lua's
--  arg[0], as main.lua reads it)
function getExeDir()
    if ExifTool.exeDir == nil then
        local script = _G.arg and _G.arg[0]
        ExifTool.exeDir = script and perl.matches(script, [=[(.*)[\\\/]]=]) or '.'
    end
    return ExifTool.exeDir
end

--..............................................................................
-- Load .ExifTool_config file from user's home directory
-- (use of noConfig is now deprecated, use configFile = '' instead)
-- (port: upstream runs this block at file scope, when `use Image::ExifTool`
--  loads the module -- after the exiftool script's BEGIN block has pushed
--  the -config files onto @configFiles.  Lua has no BEGIN that runs before
--  a require, so here the block is ExifTool.LoadConfigFiles and runs once:
--  from main right after its -config scan (where upstream's `use` stands),
--  else from the first ExifTool:new(), so that a library user can still set
--  ExifTool.configFile/noConfig after the require, as upstream's BEGIN
--  does.  The file lookup, the "Config file not found" warning and the
--  %ENV reads are upstream's; the default file is lexiftool's own
--  .lexiftool_config where there is one, else .ExifTool_config.  Where
--  upstream loads the file (`eval { require $file }`, `eval $buff`), a Lua
--  config file is loaded (loadLuaConfig above), a Perl one is read as data
--  by lexiftool.PerlConfig; one with Perl code beyond data warns "Config
--  file not supported by lexiftool (Perl code at line N: CONSTRUCT): FILE"
--  and is skipped, as with -config "")
ExifTool.configFiles = ExifTool.configFiles or { }
function ExifTool.LoadConfigFiles()
    if configLoaded then return end
    configLoaded = true
    local configFiles = ExifTool.configFiles
    if ExifTool.configFile ~= nil then perl.push(configFiles, ExifTool.configFile) end
    while not perlTruthy(ExifTool.noConfig) do
        local config = perl.shift(configFiles)
        local file, wasConfig
        if config == nil then
            config = '.ExifTool_config'
            -- get our home directory (HOMEDRIVE and HOMEPATH are used in Windows cmd shell)
            local home = perl.getenv('EXIFTOOL_HOME')
            if not perlTruthy(home) then home = perl.getenv('HOME') end
            if not perlTruthy(home) then
                local drive, path = perl.getenv('HOMEDRIVE'), perl.getenv('HOMEPATH')
                if not perlTruthy(drive) then drive = '' end
                if not perlTruthy(path) then path = '' end
                home = drive .. path
            end
            if not perlTruthy(home) then home = '.' end
            -- (port: lexiftool's own .lexiftool_config, in the same places,
            --  takes the place of .ExifTool_config)
            if perl.filetest('r', home .. '/.lexiftool_config') or
                perl.filetest('r', getExeDir() .. '/.lexiftool_config')
            then
                config = '.lexiftool_config'
            end
            -- look for the config file in 1) the home directory, 2) the program dir
            file = home .. '/' .. config
        else
            config = perl.str(config)
            if perl.length(config) == 0 then break end -- filename of "" disables configuration
            file = config
            wasConfig = 1
        end
        if file == '-' then
            -- (upstream reads the piped config file from STDIN and evals it)
            local buff = io.stdin:read(100000000) or ''
            local n = #buff
            if n == 100000000 then
                perl.warn("Piped config file is too large\n")
            elseif n > 0 then
                if isLuaConfig(file, buff) then
                    loadLuaConfig(buff, file)
                else
                    require('lexiftool.PerlConfig').Load(buff, file, applyConfig)
                end
            end
        else
            -- also check executable directory unless path is absolute
            if not perl.filetest('r', file) and not perl.isMatch(config, '^/') then
                file = getExeDir() .. '/' .. config
            end
            if not perl.filetest('r', file) then
                if wasConfig then perl.warn("Config file not found\n") end
                break
            end
            -- (upstream: `eval { require $file }`)
            local fh = io.open(file, 'rb')
            local text = fh and fh:read('a') or ''
            if fh then fh:close() end
            if isLuaConfig(file, text) then
                loadLuaConfig(text, file)
            else
                require('lexiftool.PerlConfig').Load(text, file, applyConfig)
            end
        end
        if #configFiles == 0 then break end
    end
    -- read user-defined lenses (may have been defined by script instead of config file)
    local lenses = ExifTool.UserDefinedTables.Lenses
    if lenses and #lenses > 0 then
        if not ExifTool.userLens then ExifTool.userLens = { } end
        for _, lens in ipairs(lenses) do
            ExifTool.userLens[lens] = 1
        end
    end
    -- add user-defined file types
    local userFileTypes = ExifTool.UserDefinedTables.FileTypes
    if userFileTypes and next(userFileTypes) ~= nil then
        local keys = { }
        for k in pairs(userFileTypes) do keys[#keys + 1] = k end
        for _, k in ipairs(perl.sort(keys)) do
            local fileInfo = userFileTypes[k]
            local type_ = perl.uc(k)
            if type(fileInfo) ~= 'table' then
                fileTypeLookup[type_] = fileInfo
                goto nextType
            end
            do
                local baseType = fileInfo.BaseType
                if perlTruthy(baseType) then
                    if perlTruthy(fileInfo.Description) then
                        fileTypeLookup[type_] = { baseType, fileInfo.Description }
                    else
                        fileTypeLookup[type_] = baseType
                    end
                    if fileInfo.Writable ~= nil and not perlTruthy(fileInfo.Writable) then
                        -- first make sure we are using an actual base type and not a derived type
                        while perlTruthy(baseType) and type(fileTypeLookup[baseType]) ~= 'table' do
                            baseType = fileTypeLookup[baseType]
                        end
                        baseType = baseType or ''
                        -- mark this type as not writable
                        if not noWriteFile[baseType] then noWriteFile[baseType] = { } end
                        perl.push(noWriteFile[baseType], type_)
                    end
                else
                    fileTypeLookup[type_] = { type_, perlTruthy(fileInfo.Description) and fileInfo.Description or type_ }
                    moduleName[type_] = 0 -- not supported
                    if perlTruthy(fileInfo.Magic) then
                        magicNumber[type_] = fileInfo.Magic
                        local found
                        for _, t in ipairs(fileTypes) do
                            if t == type_ then found = true break end
                        end
                        if not found then perl.push(fileTypes, type_) end
                    end
                end
                if fileInfo.MIMEType ~= nil then mimeType[type_] = fileInfo.MIMEType end
            end
            ::nextType::
        end
    end
end

return ExifTool
