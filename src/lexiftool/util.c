/*------------------------------------------------------------------------------
 * File:         lexiftool/util.c
 *
 * Description:  Native C helper functions for data processing that are too
 *               slow in Lua (module `lexiftool.util`): base64, a protobuf
 *               reader, the HDRP key stream of Google maker notes and the
 *               byte loop of Nikon.Decrypt, and the fast paths of the perl
 *               facade's most called functions. Kept apart from lexiftool.sys, which
 *               covers OS primitives ($^O, setenv, chmod, ...), not data
 *               processing. Each function here takes its data as a Lua
 *               string or as a carray (the mutable buffer the port uses
 *               for Perl's scalar references, read through lua-carray's C
 *               API, carray_capi.h).
 *
 *                 base64decode(data)  Image::ExifTool::XMP::DecodeBase64 in
 *                                     one pass: the data up to the first
 *                                     byte that is neither a base64
 *                                     character, '=' nor white space, with
 *                                     '=' and white space ignored, decoded
 *                                     in groups of four characters to three
 *                                     bytes, a trailing partial group to as
 *                                     many bytes as its bits fill (two
 *                                     characters: one byte, three: two; a
 *                                     single one: upstream's zero bytes, see
 *                                     the function)
 *                 pbRecord(data, pos) Image::ExifTool::Protobuf::ReadRecord
 *                                     at the 0-based position pos: buff,
 *                                     id, type, newpos, bit0 -- or false
 *                                     for a record the Lua version has to
 *                                     read (see below)
 *                 pbIsProtobuf(data)  Image::ExifTool::Protobuf::IsProtobuf:
 *                                     true, false, or nil for data the Lua
 *                                     version has to check
 *                 pbWalk(data, dirStart, dirEnd, dataPos, dirInfo, tagTbl,
 *                        et, dirName, cb)
 *                                     the record loop of
 *                                     Image::ExifTool::Protobuf::
 *                                     ProcessProtobuf at its top level,
 *                                     sub-messages included: pos, bit0
 *                                     (see util_pbWalk)
 *                 hdrpDecrypt(data)   the key stream of
 *                                     Image::ExifTool::Google::ProcessHDRP
 *                                     (xorshift64*, fixed seed) applied to
 *                                     the data after the "HDRP\x02" or
 *                                     "\x03" header: a string of the same
 *                                     length
 *                 truthy(v)           perl.truthy, Perl truthiness of a
 *                                     port value: nil, false, the number 0
 *                                     (integer or float, also -0.0), '' and
 *                                     '0' are false, a carray is tested by
 *                                     its bytes (empty or "0": false),
 *                                     everything else is true
 *                 packU(...)          perl.pack's 'U*' / 'C0U*' for a list
 *                                     of integers 0..0x7FFFFFFF: each as its
 *                                     UTF-8 bytes (utf8.char's encoding),
 *                                     in one string -- or nil when any value
 *                                     is something else, for the Lua path
 *                 unpackInts(s, pos, count, size, big)
 *                                     count unsigned integers of size (2 or
 *                                     4) bytes, big- or little-endian, read
 *                                     from the 0-based position pos of the
 *                                     string s: perl.unpack's 'n*', 'v*',
 *                                     'N*' and 'V*'
 *                 unpackHex(s, pos, counts, withOff, base)
 *                                     perl.unpack of a template of 'H'
 *                                     codes alone, each with an even count
 *                                     or '*' (counts: the list, -1 for '*'):
 *                                     one string of lower-case hex digits
 *                                     per code (see below)
 *                 nikonDecrypt(data, ci, cj, ck)
 *                                     the byte loop of
 *                                     Image::ExifTool::Nikon::Decrypt from
 *                                     the state ci, cj, ck: the bytes of data
 *                                     decrypted, a string of the same length
 *                 substr(lua), length(lua), join(lua), str(lua),
 *                 lc(lua), ref(lua), int(lua), grep(lua, test, str),
 *                 matches(lua, matchpos), isMatch(lua, NCAPT, test, find),
 *                 subst(lua, REPL_CACHE, gsub)
 *                                     facade fast paths: each returns the C
 *                                     function the facade installs as
 *                                     perl.<name>, which takes the common
 *                                     arguments itself and hands every
 *                                     other call to lua, the facade's Lua
 *                                     version (see below)
 *                 keysCopy(h, list)   a fresh copy of list when the table h
 *                                     has exactly the keys in list, else nil:
 *                                     the check of perl.keys's key cache
 *                 sortedKeys(h)       the keys of h in perl.keys's order
 *                                     (bytewise by name, an integer named by
 *                                     its decimal digits, before a string of
 *                                     the same name) when every key is a
 *                                     string or an integer, else nil: the
 *                                     sort of perl.keys on a cache miss
 *                 dropKeys(list, skip)
 *                                     list without the elements k for which
 *                                     skip[k] is true, in place, in order:
 *                                     TagTableKeys's loop over the special
 *                                     keys
 *                 addDirScan(keys, tagTable, editDirs, addDirs, parent,
 *                            addDirHash, editDirHash, getTagInfoList)
 *                                     the loop of Writer.pl's GetAddDirHash
 *                                     over the tag IDs in keys (see below)
 *                 getIntFn(lua, order, size, signed), setIntFn(lua, order,
 *                 size)               Get8s .. Get32u and Set16u/Set32u as C
 *                                     closures over their upstream lines
 *                                     (lua), as the facade fast paths
 *                 fread(fp, len)      RandomAccess's read of an open io
 *                                     library file handle: the data, nil at
 *                                     the end of the file or on an error,
 *                                     false for a call it does not take
 *                 freadline(fp, rs)   RandomAccess's direct ReadLine (Perl's
 *                                     `<$fp>` with `$/` = rs) of an open io
 *                                     library file handle: the line, '' at
 *                                     the end, false for a call it does not
 *                                     take
 *                 fixupShift(pointers, start, shift, dataPt, size, big)
 *                                     the pointer loop of Fixup::ApplyFixup
 *                                     as far as it can: the index of the
 *                                     first pointer left to the Lua loop
 *                 xmpElement(data, pos, end)
 *                                     the element scan of XMP.pm's
 *                                     ParseXMPElement: the next element
 *                                     from pos and the end of its value
 *                                     (prop, attrs, valStart, valEnd,
 *                                     wasComment, pos), see below
 *                 xmpAttr(attrs, pos) one attribute of ParseXMPElement's
 *                                     attribute loop: attr, val, pos
 *                 groupFind(groups, grp, lc)
 *                                     GroupMatches's loop over the group
 *                                     names of a tag (a name without regex
 *                                     characters): true if one is grp
 *                 tagKeyGrep(tagHash, tag, list)
 *                                     SetFoundTags's loop over the tag keys
 *                                     for "Tag" and its copies "Tag (N)"
 *                 pdfUnpredict(stream, cols)
 *                                     the 'up' anti-predictor of PDF.pm's
 *                                     DecodeStream: the decoded data, or
 *                                     nil and the bad filter byte
 *                 pdfNested(data, pos, delim)
 *                                     the scan of PDF.pm's ReadToNested:
 *                                     the end of the nested object, nil
 *                                     for more data, false and the position
 *                                     after a comment's '%'
 *                 pdfArray(data, pos, list), pdfDict(data, pos, dict, tags)
 *                                     the loops of PDF.pm's ExtractObject
 *                                     over the values of an array and the
 *                                     entries of a dictionary: the values
 *                                     that are not nested saved, the match
 *                                     of any other handed back
 *                 gmtime64(time)      Perl_gmtime64_r (Perl's time64.c) of
 *                                     a time in seconds (a number within
 *                                     pp_gmtime's bounds): sec, min, hour,
 *                                     mday, mon (0-based), year (since
 *                                     1900), wday, yday as integers
 *                 rockVersion         the rock version ("scm-0", "X.Y.Z-N")
 *                                     as a string, present only in a
 *                                     LuaRocks build (see below)
 *
 * Port notes:   Optional in principle -- every function stands in for one
 *               Lua function of the port -- but required by the build like
 *               lexiftool.sys: perl.lua and the modules call it directly.
 *               Needs only the C runtime; the carray C API is a header
 *               (carray_capi.h, from lua-carray, MIT), the carray module
 *               itself is looked up through the metatable of the argument,
 *               so a build without carray support is not possible but a
 *               string argument never touches it.
 *
 *               base64decode is upstream's DecodeBase64 (XMP.pm) without
 *               its detour through uuencode: upstream rewrites the text to
 *               the uuencode alphabet (tr, which also drops '=' and white
 *               space), cuts it into chunks of 60 characters and unpacks
 *               each with a length byte of chunk * 3 / 4 -- integer
 *               division, so a partial chunk of r characters beyond the
 *               groups of four yields r * 3 / 4 bytes, missing characters
 *               reading as zero bits. This decoder produces the same bytes
 *               directly; a large base64 payload (the HDR data of a Google
 *               JPEG, tens of kilobytes) took a fifth of the file's time in
 *               the Lua version.
 *
 *               pbRecord and pbIsProtobuf are ReadRecord/IsProtobuf of
 *               Protobuf.pm (via the port's Protobuf.lua, which keeps its
 *               own reader as the fallback) for the values a lua_Integer
 *               holds exactly: a VarInt of up to 9 bytes is below 2^63. A
 *               record with a VarInt of 10 or more bytes (upstream's
 *               `$mult *= 128` past 2^63: UVs, doubles, the 33-byte limit)
 *               is not read here at all -- pbRecord returns false,
 *               pbIsProtobuf nil, and Protobuf.lua reads the record (or the
 *               whole buffer) the old way, so those semantics stay in one
 *               place. The data ends at its length, as in upstream (not at
 *               the directory end); lengths are compared as len > n - pos,
 *               the form that cannot overflow. On an error the position and
 *               bit 0 are what upstream leaves in $$dirInfo{Pos} and
 *               {Bit0}: past the bytes of a truncated VarInt, before the
 *               payload of a truncated fixed-size or LEN payload, after the
 *               header for the wire types 6 and 7. Profiled on the Google
 *               HDRP data of a JPEG (~23 000 records, half of them from
 *               IsProtobuf), the Lua reader was more than half of the
 *               file's time.
 *
 *               pbWalk walks ProcessProtobuf's records for Protobuf.lua when
 *               neither Unknown nor Verbose (nor HtmlDump) is set: a record
 *               the loop body (ProcessRecord there) would only read and
 *               skip -- no tag info and not LEN, an Unknown tag that is not
 *               LEN, or an Unknown LEN without (or with a false) IsProtobuf
 *               flag that it would not set -- is skipped here, an Unknown
 *               sub-message it would process (flag set, IsProtobuf true, no
 *               Format, no SubDirectory) is entered here, and every other
 *               record is handed to the Lua callback, which runs the loop
 *               body for it; a sub-message the callback finds (after
 *               AddTagToTable and setting the flag) comes back as a result
 *               and is entered here too, so the walker is never re-entered
 *               from its callback for a sub-message. Iterative: a fixed
 *               array of PBW_MAXDEPTH levels on the C stack, three Lua
 *               stack slots per level (prefix, and the level's data string
 *               and %subdir, made only when a record of the level goes to
 *               Lua). Upstream has no depth limit of its own, and neither
 *               has the Lua loop beyond the Lua stack (LUAI_MAXSTACK, more
 *               than 20 000 levels in Lua 5.4 and 5.5, with memory growing
 *               with the square of the depth); a sub-message below the
 *               walker's levels therefore goes to the callback, which then
 *               recurses in Lua as before -- no new limit, the same
 *               behaviour beyond it. The tag key is built as Lua's
 *               concatenation of the integer id makes it, the lookups are
 *               lua_gettable/lua_geti/lua_getfield (metamethods as in Lua),
 *               a value of an unexpected type goes to Lua; the reader is
 *               pb_read_record, which also skips a type-0 payload of 10 or
 *               more bytes (only its position is needed, upstream's 34-byte
 *               limit included). Google.jpg: of the ~11 100 records of
 *               the loop (~1450 ProcessProtobuf calls) 550 go to Lua in a
 *               fresh process (372 new Unknown sub-messages, 51 HandleTag),
 *               48 in a later command of a -stay_open session.
 *
 *               hdrpDecrypt is the loop of upstream's ProcessHDRP (Google.pm)
 *               from the padding to the removal of the padding: the data
 *               padded with zeros to a multiple of 8 bytes, unpacked as
 *               little-endian 32-bit words, each pair XORed with the low and
 *               the high half of the next xorshift64* key (seed
 *               0x2515606b4a7791cd, shifts 12/25/27, multiplier
 *               0x2545f4914f6cdd1d, all modulo 2^64), packed again and cut
 *               to the original length. Word i of the pair is byte i*4..i*4+3
 *               of the block and its key half is the little-endian bytes of
 *               the key, so each block is XORed bytewise with the key's
 *               eight bytes, least significant first; the bytes of a
 *               partial last block see the same bytes of their key, and the
 *               zero padding, which upstream encrypts and then removes, is
 *               never made. In Lua the unpack/pack 'V*' round trip took
 *               about 2 ms for the 28 KB block of a Google JPEG (here: 20
 *               microseconds), and table.unpack of all words is bounded by
 *               the Lua stack (~4 MB of data).
 *
 *               gmtime64 is the calendar arithmetic of Perl's own gmtime
 *               (time64.c, Perl_gmtime64_r; perl/time.lua's T64 has the rest of
 *               pp_gmtime and the localtime around it), formerly in Lua:
 *               ConvertUnixTime takes it for every local time through
 *               TimeZoneString, and the Lua version (a loop over the years
 *               since 2008 and the months, a table per call) was 2.2 of the
 *               9 microseconds of a call. Doubles as in time64.c, but
 *               floor/ceil/fmod are done here by integer conversion (see
 *               t64_floor), so the module still needs no libm; no state,
 *               only constant tables, and nothing of the C library's
 *               gmtime/localtime.
 *
 *               unpackInts is the reader of perl/pack.lua's unpack fast path
 *               for a template of one of these codes with '*': the values
 *               straight onto the stack, where the Lua reader made a format
 *               string of count codes for string.unpack, a table of its
 *               results and table.unpack of it. XMP's unpack('n*', $buff)
 *               converts a whole UTF-16 packet, one value per character.
 *               unpackHex is the reader for a template of 'H' codes alone:
 *               Sony's PrintHex unpacks every unknown cipher block with
 *               'H2' x length (with -u most of the time of a Sony JPEG), and
 *               Protobuf's hex values take 'H*' and 'H8'. The general loop
 *               made a hex string per code a byte at a time in Lua; the
 *               values here are its lines' (count / 2 bytes, at most what is
 *               left, '' for none, the position moved by it).
 *
 *               nikonDecrypt is the byte loop of Nikon's Decrypt, which
 *               decrypts the encrypted maker note blocks when reading and
 *               again when writing: per byte an element of unpack 'C*', the
 *               cipher step and an element of pack 'C*' in Lua, most of the
 *               time of writing a Nikon JPEG. The loop stays in a comment at
 *               the call; test_util_maker.lua runs it against the helper,
 *               and unpackHex against the general loop.
 *
 *               The facade fast paths stand in for the facade functions
 *               every ported module calls most, thousands of times per file
 *               (perl/core.lua, "Fast paths in C"): a C function that takes
 *               the common case itself -- a Lua string subject, integer
 *               offsets, a replacement already translated -- saves the Lua
 *               call frame and the type tests. Every other call goes to the
 *               Lua version (the closure's first upvalue) unchanged, with
 *               all its arguments, and returns all its results
 *               (util_fallback): undef and numbers as subjects, warnings
 *               and errors stay in the Lua version alone. The other
 *               upvalues are the facade's own tables and functions that the
 *               Lua version uses (NCAPT, REPL_CACHE, lpcre.matchpos, test,
 *               find, gsub, perl.str); they are read, never written.
 *               Covered: substr with integer offset and length of a string
 *               inside it, of a carray of bytes inside its data, and of a
 *               writable carray of bytes with a string replacement (the Lua
 *               version's clamping, the part overwritten in place when the
 *               replacement has its length, else removed and inserted;
 *               Perl_translate_substr_offsets as substrRange in core.lua;
 *               offsets beyond +-2^62 go to Lua, so no sum overflows),
 *               length of a string, a carray of bytes or undef, join of a
 *               string separator and a plain list of strings and integers
 *               (an integer as perl.str writes it), str of a string, an integer
 *               (as string.format('%d')), undef or a boolean, lc of a string
 *               (ASCII A-Z only, whatever the locale, as asciiLower), ref of
 *               anything but a table, int of an integer, of a float
 *               strictly between -2^63 and 2^63 (truncated: floor and ceil
 *               as the Lua version) and of a string of 1 to 18 ASCII digits
 *               (a PDF xref table has two per object),
 *               grep of a string pattern over a table (lpcre.test of each
 *               element, perl.str of one that is not a string: ExifTool's
 *               Init greps the object's keys per file), matches/isMatch of
 *               a string or byte carray subject with a non-negative integer
 *               position (the carray handed to lpcre as the Lua version
 *               does: ReadToNested and ExtractObject match on one), subst of
 *               a string with a cached replacement string and no flag or 'g'
 *               (an invalid flag raises the Lua version's error here, at
 *               the same level). test_util.lua compares each with its Lua
 *               version.
 *
 *               The write path helpers take the loops a write runs over
 *               every tag ID of a large tag table or every pointer of a
 *               directory. keysCopy is the check of perl.keys's cache of
 *               sorted key lists (perl/core.lua): the hash has as many keys
 *               as the list (counted with lua_next) and each element of the
 *               list is one of them (lua_rawget), both raw as next/rawget in
 *               the Lua version, and the copy is made at its final size.
 *               sortedKeys is the sort of perl.keys on a cache miss when
 *               every key is a string or an integer and the host collates
 *               bytewise (the facade's BYTE_ORDER): the first sort of a tag
 *               table such as Exif::Main was most of a write's one-time
 *               cost in perl.keys. The facade's Lua sort stays live for every
 *               other case; test_util_write.lua compares the two.
 *               dropKeys is TagTableKeys's filter of the special keys
 *               (lexiftool.lua). addDirScan is GetAddDirHash's loop
 *               (Writer.lua): the tag IDs in the order of TagTableKeys (the
 *               order in which a SubDirectory without DirName shared by two
 *               tags gets its name), the value of each read with metamethods, a table
 *               without [1] as a list of itself, a table with [1] read up to
 *               its first nil as ipairs does, any other value handed to
 *               GetTagInfoList (getTagInfoList), which turns a name into a
 *               tag info hash as before; per tag info the body with Lua
 *               truth for SubDirectory, Perl truth (truthy) for DirName and
 *               the two hashes, and lua_compare for `eq $parent`. Exif::Main
 *               has several hundred tag IDs and is scanned once per IFD;
 *               the Lua loop was the largest part of writing a camera JPEG.
 *               getIntFn/setIntFn are built like the facade fast paths: the
 *               Lua function is the upstream line (DoUnpackStd/DoUnpack,
 *               DoPackStd), the closure reads a string or a byte carray
 *               with an integer position and the value inside it in the
 *               byte order of the order table (SetByteOrder keeps it), packs
 *               an integer that fits without data or into a byte carray
 *               inside it, and hands every other call to the Lua function.
 *               fread reads an open file handle (luaL_Stream, LUA_FILEHANDLE)
 *               as fp:read(len) does -- clearerr, fread, nil at the end of
 *               the file or on ferror -- but the first 8 KB before the
 *               rest: fp:read sets up a buffer of len bytes first, and the
 *               JPEG writer copies the rest of a file in 64 KB reads.
 *               fixupShift runs ApplyFixup's loop (pointer += start; with a
 *               shift, the signed value there plus the shift written back
 *               unsigned) up to the first pointer the Lua loop has to take
 *               (not an integer, outside the data, a sum that does not fit),
 *               and returns its index; the Lua loop goes on from there.
 *               Where a helper replaces a whole Lua block (keysCopy,
 *               dropKeys, addDirScan), that block stays in a comment at the
 *               call; test_util_write.lua runs it against the helper.
 *
 *               The read path helpers take blocks of the XMP parser and of
 *               the tag selection, again each a block that stays in a
 *               comment at its call (test_util_read.lua runs them against
 *               the helpers). xmpElement is ParseXMPElement's search for
 *               the next element (skipping "<?" and "</" tokens, CDATA and
 *               comments) and for its closing token, counting nested
 *               elements of the same name: per element and nesting level
 *               the Lua lines made a few regex matches over the rest of the
 *               XMP, and an XMP packet has hundreds of elements. The
 *               patterns are spelled out on the bytes (at each '<', the
 *               alternatives in their order, the greedy runs and the first
 *               '>' after them, which is where every one of these matches
 *               ends); the data is a string or a byte carray, and the error
 *               messages are the Lua lines' own. xmpAttr is one round of
 *               the attribute loop for attributes the regex way (the Lua
 *               lines' short branch, upstream's for attribute lists under
 *               2000 bytes): the name before `\s*=\s*` and a quote, the value
 *               up to the same quote, the position after it. groupFind is
 *               GroupMatches's loop over the group names of a tag for a
 *               group without regex characters (WritePDF's ImageInfo
 *               selects 'PDF:*', a few hundred tags with nine names each).
 *               tagKeyGrep is SetFoundTags's loop for a requested tag with
 *               Duplicates or a group: the keys matching /^TAG( \(|$)/i of
 *               a tag of [-_A-Za-z0-9], compared bytewise with ASCII case
 *               folding (WritePDF asks for three such tags).
 *
 *               The PDF helpers take the parser's inner loops (PDF.pm),
 *               each a block that stays in a comment at its call
 *               (test_util_pdf.lua runs them against the helpers).
 *               pdfUnpredict is DecodeStream's 'up' predictor, which decodes
 *               the xref stream of every PDF 1.5 or later file that has one:
 *               per row of a few bytes a table.unpack and a pack in Lua, most
 *               of the time of such a file. pdfNested is ReadToNested's scan
 *               for the delimiter that closes the object, the regex
 *               /(\\*)(\(|\)|<{1,2}|>{1,2}|\[|\]|%)/ spelled out on the
 *               bytes (the first delimiter byte, the backslashes before it,
 *               a doubled '<' or '>') and the nesting list kept in the
 *               caller's table; it stops where the Lua lines read more data,
 *               remove a comment or return. pdfArray and pdfDict are
 *               ExtractObject's loops for the values that are not nested
 *               (numbers, names, references, booleans): the patterns spelled
 *               out on the bytes with PCRE2's \s and \d without UTF (the
 *               default tables: \s is the six bytes \t \n \v \f \r and
 *               space), including the backtracking of the dictionary pattern
 *               that gives the last byte of a name to its value when only
 *               white space follows it; a nested value, and in a dictionary
 *               a tag already saved (the duplicate warning), go back to Lua
 *               with their match. freadline is Perl's `<$fp>` for
 *               RandomAccess's direct ReadLine: getc through the stream's
 *               buffer up to and including the separator, where the Lua path
 *               reads a chunk of 8 KB and seeks back past the separator for
 *               every line.
 *
 *               rockVersion is the version of the rockspec that built the
 *               module: the rockspec passes it as the define
 *               LEXIFTOOL_ROCK_VERSION=<version> (unquoted, a quoted string
 *               would not survive every compiler's command line), which is
 *               stringified here. src/lexiftool.lua makes the port version
 *               "<version> (LuaRocks)" from it when no build identity
 *               (_G.LEXIFTOOL_PORT_VERSION) is set. The Makefile, the
 *               standalone and the C API builds do not define it, so the
 *               field is absent there.
 *
 *               Windows (not driven by the Makefile):
 *                 MinGW: gcc -O2 -shared -I<lua>/include -o util.dll src/lexiftool/util.c <lua>/lua54.dll
 *                 MSVC:  cl /O2 /LD /I<lua>\include src\lexiftool\util.c <lua>\lua54.lib /Fe:util.dll
 *----------------------------------------------------------------------------*/

#include <limits.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "lua.h"
#include "lauxlib.h"

#define CARRAY_CAPI_IMPLEMENT_GET_CAPI 1
#include "carray_capi.h"

#if defined(LEXIFTOOL_LUA_VERSION_NUM) && LEXIFTOOL_LUA_VERSION_NUM != LUA_VERSION_NUM
#  error "lua.h does not match the Lua version this module is built for (check LUA_INCDIR)"
#endif

/* The bytes of argument idx: a Lua string, or a carray of one-byte
 * elements read through its C API. The pointer is valid as long as the
 * argument stays on the stack and the carray is not modified. */
static const unsigned char* util_bytes_arg(lua_State* L, int idx, size_t* len) {
    if (lua_type(L, idx) == LUA_TSTRING) {
        return (const unsigned char*)lua_tolstring(L, idx, len);
    }
    if (lua_type(L, idx) == LUA_TUSERDATA) {
        const carray_capi* capi = carray_get_capi(L, idx, NULL);
        if (capi) {
            carray_info info;
            const carray* a = capi->toReadableCarray(L, idx, &info);
            if (a && info.elementSize == 1) {
                *len = info.elementCount;
                if (info.elementCount == 0) return (const unsigned char*)"";
                return (const unsigned char*)capi->getReadableElementPtr(a, 0, info.elementCount);
            }
        }
    }
    luaL_argerror(L, idx, "string or carray of bytes expected");
    return NULL;
}

/* base64decode(data) -> string: see the header. The table maps a byte to
 * its 6-bit value, B64_SKIP for '=' and white space (" \t\n\r\f", the set
 * of upstream's regex) and B64_END for anything else, where the data ends.
 * A constant with its initializer rather than filled at load time: the
 * module is opened once per lua_State, and the C API runs the states of
 * several sessions in parallel threads, so a table refilled by a second
 * luaopen while another thread decodes could be seen half done (B64_END
 * for a base64 character: the data cut short). Generated from the rules
 * above: every byte B64_END (65); then "A-Za-z0-9+/" -> 0..63; '=' and
 * " \t\n\r\f" -> B64_SKIP (64). */
enum { B64_SKIP = 64, B64_END = 65 };
static const unsigned char b64_table[256] = {
    /* 0x00 */ 65, 65, 65, 65, 65, 65, 65, 65, 65, 64, 64, 65, 64, 64, 65, 65,
    /* 0x10 */ 65, 65, 65, 65, 65, 65, 65, 65, 65, 65, 65, 65, 65, 65, 65, 65,
    /* 0x20 */ 64, 65, 65, 65, 65, 65, 65, 65, 65, 65, 65, 62, 65, 65, 65, 63,
    /* 0x30 */ 52, 53, 54, 55, 56, 57, 58, 59, 60, 61, 65, 65, 65, 64, 65, 65,
    /* 0x40 */ 65,  0,  1,  2,  3,  4,  5,  6,  7,  8,  9, 10, 11, 12, 13, 14,
    /* 0x50 */ 15, 16, 17, 18, 19, 20, 21, 22, 23, 24, 25, 65, 65, 65, 65, 65,
    /* 0x60 */ 65, 26, 27, 28, 29, 30, 31, 32, 33, 34, 35, 36, 37, 38, 39, 40,
    /* 0x70 */ 41, 42, 43, 44, 45, 46, 47, 48, 49, 50, 51, 65, 65, 65, 65, 65,
    /* 0x80 */ 65, 65, 65, 65, 65, 65, 65, 65, 65, 65, 65, 65, 65, 65, 65, 65,
    /* 0x90 */ 65, 65, 65, 65, 65, 65, 65, 65, 65, 65, 65, 65, 65, 65, 65, 65,
    /* 0xa0 */ 65, 65, 65, 65, 65, 65, 65, 65, 65, 65, 65, 65, 65, 65, 65, 65,
    /* 0xb0 */ 65, 65, 65, 65, 65, 65, 65, 65, 65, 65, 65, 65, 65, 65, 65, 65,
    /* 0xc0 */ 65, 65, 65, 65, 65, 65, 65, 65, 65, 65, 65, 65, 65, 65, 65, 65,
    /* 0xd0 */ 65, 65, 65, 65, 65, 65, 65, 65, 65, 65, 65, 65, 65, 65, 65, 65,
    /* 0xe0 */ 65, 65, 65, 65, 65, 65, 65, 65, 65, 65, 65, 65, 65, 65, 65, 65,
    /* 0xf0 */ 65, 65, 65, 65, 65, 65, 65, 65, 65, 65, 65, 65, 65, 65, 65, 65
};

static int util_base64decode(lua_State* L) {
    size_t n, i, m = 0;              /* m: the base64 characters taken */
    const unsigned char* s = util_bytes_arg(L, 1, &n);
    luaL_Buffer b;
    unsigned q[4];
    int k = 0;
    luaL_buffinit(L, &b);
    for (i = 0; i < n; i++) {
        unsigned v = b64_table[s[i]];
        if (v == B64_SKIP) continue;
        if (v == B64_END) break;
        m++;
        q[k++] = v;
        if (k == 4) {
            char out[3];
            out[0] = (char)((q[0] << 2) | (q[1] >> 4));
            out[1] = (char)(((q[1] << 4) | (q[2] >> 2)) & 255);
            out[2] = (char)(((q[2] << 6) | q[3]) & 255);
            luaL_addlstring(&b, out, 3);
            k = 0;
        }
    }
    if (k > 1) {                     /* a partial group of k characters: k * 3 / 4 bytes */
        char out[2];
        size_t count = (size_t)(k * 3 / 4);      /* 2 -> 1, 3 -> 2 */
        while (k < 4) q[k++] = 0;                /* missing characters read as zero bits */
        out[0] = (char)((q[0] << 2) | (q[1] >> 4));
        out[1] = (char)(((q[1] << 4) | (q[2] >> 2)) & 255);
        luaL_addlstring(&b, out, count);
    } else if (k == 1 && m % 60 != 1) {
        /* upstream's quirk, kept for byte-identical output: a single
         * character beyond the groups of four is not reached by the chunk's
         * length byte (r * 3 / 4 = 0 bytes for it), so unpack 'u' takes it
         * for the length character of a second line and yields that many
         * zero bytes from the missing data -- unless it is a chunk of its
         * own (the 61st character): a length byte of ' ' ends the unpack
         * before it */
        unsigned i2;
        for (i2 = 0; i2 < q[0]; i2++) luaL_addchar(&b, '\0');
    }
    luaL_pushresult(&b);
    return 1;
}

/* ---- protobuf ----------------------------------------------------------- */

/* the values below 2^63 must be exact lua_Integers */
typedef char pb_check_lua_integer_64[sizeof(lua_Integer) == 8 ? 1 : -1];

enum { PB_OK, PB_FAIL, PB_LONG };   /* read, upstream's undef, fallback to Lua */

typedef struct {
    const unsigned char* s;
    size_t n;       /* the data length (upstream: length $$dataPt) */
    size_t pos;     /* upstream's $$dirInfo{Pos} */
    int bit0;       /* upstream's $$dirInfo{Bit0}, -1 while not set here */
} pb_reader;

/* upstream's VarInt: bit 0 of the first byte goes to bit0 as soon as it is
 * read; a truncated VarInt leaves pos past the bytes it read; PB_LONG once
 * a 10th byte would be needed (the value could exceed 2^63 - 1) */
static int pb_varint(pb_reader* r, uint64_t* out) {
    size_t pos = r->pos;
    uint64_t val;
    unsigned b;
    int k;
    if (pos >= r->n) return PB_FAIL;
    b = r->s[pos++];
    val = b & 0x7f;
    r->bit0 = (int)(val & 1);
    for (k = 1; b & 0x80; k++) {
        if (k == 9) return PB_LONG;
        if (pos >= r->n) { r->pos = pos; return PB_FAIL; }
        b = r->s[pos++];
        val |= (uint64_t)(b & 0x7f) << (7 * k);
    }
    r->pos = pos;
    *out = val;
    return PB_OK;
}

typedef struct {
    int hdr;            /* the header was read (id and type are set) */
    lua_Integer id;
    int type;
    uint64_t ival;      /* the payload of type 0 */
    size_t start, len;  /* the payload of the other types (len 0: '') */
} pb_record;

/* upstream's ReadRecord: PB_OK with the payload in rec, PB_FAIL for its
 * undef (rec->hdr tells whether id and type are known), PB_LONG */
static int pb_read_record(pb_reader* r, pb_record* rec) {
    uint64_t val, len;
    size_t need = 0;
    int st;
    rec->hdr = 0;
    rec->start = 0;
    rec->len = 0;
    st = pb_varint(r, &val);
    if (st != PB_OK) return st;
    rec->hdr = 1;
    rec->id = (lua_Integer)(val >> 3);
    rec->type = (int)(val & 7);
    switch (rec->type) {
    case 0:                             /* VarInt */
        return pb_varint(r, &rec->ival);
    case 1: need = 8; break;            /* 64-bit number */
    case 5: need = 4; break;            /* 32-bit number */
    case 2:                             /* string, bytes or protobuf */
        st = pb_varint(r, &len);
        if (st == PB_LONG) return st;
        /* upstream `if ($len)`: an unreadable or zero length is '' */
        if (st == PB_FAIL || len == 0) return PB_OK;
        if (len > r->n - r->pos) return PB_FAIL;
        need = (size_t)len;
        break;
    case 3: case 4:                     /* (deprecated start/end group) */
        return PB_OK;
    default:                            /* 6, 7: no payload, upstream's undef */
        return PB_FAIL;
    }
    if (need > r->n - r->pos) return PB_FAIL;
    rec->start = r->pos;
    rec->len = need;
    r->pos += need;
    return PB_OK;
}

/* pbRecord(data, pos) -> buff, id, type, newpos, bit0 | false: see the
 * header. buff is nil on upstream's undef, id and type then as far as they
 * were read; bit0 is nil when no byte was read. false (a VarInt of 10 or
 * more bytes, or a position that is no integer or negative) leaves the
 * record to the Lua reader. */
static int util_pbRecord(lua_State* L) {
    pb_reader r;
    pb_record rec;
    int isnum, st;
    lua_Integer pos;
    r.s = util_bytes_arg(L, 1, &r.n);
    pos = lua_tointegerx(L, 2, &isnum);
    if (!isnum || pos < 0) { lua_pushboolean(L, 0); return 1; }
    r.pos = (size_t)pos;
    r.bit0 = -1;
    if (r.pos > r.n) {              /* nothing to read: upstream's undef */
        lua_pushnil(L); lua_pushnil(L); lua_pushnil(L);
        lua_pushinteger(L, pos);
        lua_pushnil(L);
        return 5;
    }
    st = pb_read_record(&r, &rec);
    if (st == PB_LONG) { lua_pushboolean(L, 0); return 1; }
    if (st == PB_FAIL) lua_pushnil(L);
    else if (rec.type == 0) lua_pushinteger(L, (lua_Integer)rec.ival);
    else lua_pushlstring(L, (const char*)r.s + rec.start, rec.len);
    if (rec.hdr) {
        lua_pushinteger(L, rec.id);
        lua_pushinteger(L, rec.type);
    } else {
        lua_pushnil(L); lua_pushnil(L);
    }
    lua_pushinteger(L, (lua_Integer)r.pos);
    if (r.bit0 < 0) lua_pushnil(L); else lua_pushinteger(L, r.bit0);
    return 5;
}

/* pbIsProtobuf(data) -> true | false | nil: upstream's IsProtobuf (all
 * records read, ending exactly at the end of the data); nil leaves the
 * check to the Lua version (a VarInt of 10 or more bytes) */
static int util_pbIsProtobuf(lua_State* L) {
    pb_reader r;
    pb_record rec;
    r.s = util_bytes_arg(L, 1, &r.n);
    r.pos = 0;
    r.bit0 = -1;
    for (;;) {
        int st = pb_read_record(&r, &rec);
        if (st == PB_LONG) { lua_pushnil(L); return 1; }
        if (st == PB_FAIL) { lua_pushboolean(L, 0); return 1; }
        if (r.pos == r.n) { lua_pushboolean(L, 1); return 1; }
    }
}

/* ---- protobuf walker ---------------------------------------------------- */

/* upstream's VarInt for the payload of a type-0 record, of any length up
 * to its limit (34 bytes), by position only: PB_OK or PB_FAIL. bit0 is
 * that of the first byte, as upstream sets it. */
static int pb_skip_varint(pb_reader* r) {
    size_t pos = r->pos;
    unsigned b;
    int i = 0;
    if (pos >= r->n) return PB_FAIL;
    b = r->s[pos++];
    r->bit0 = (int)(b & 1);
    while (b & 0x80) {
        if (pos >= r->n) { r->pos = pos; return PB_FAIL; }
        b = r->s[pos++];
        if (!(b & 0x80)) break;
        if (++i > 32) { r->pos = pos; return PB_FAIL; }   /* upstream's limit */
    }
    r->pos = pos;
    return PB_OK;
}

/* pb_read_record, except that a type-0 payload of 10 or more bytes is
 * skipped (PB_OK, *noval = 1: rec->ival is not set) where pb_read_record
 * answers PB_LONG; PB_LONG remains for a header or a length of 10+ bytes */
static int pb_read_record_skip(pb_reader* r, pb_record* rec, int* noval) {
    size_t start = r->pos;
    int st = pb_read_record(r, rec);
    *noval = 0;
    if (st == PB_LONG && rec->hdr && rec->type == 0) {
        uint64_t v;
        r->pos = start;                 /* the header again, then the payload */
        if (pb_varint(r, &v) != PB_OK) return PB_LONG;
        *noval = 1;
        return pb_skip_varint(r);
    }
    return st;
}

/* upstream's IsProtobuf of s[0..n): 1 or 0, -1 for a header or a length of
 * 10 or more bytes (the Lua reader decides) */
static int pb_is_protobuf(const unsigned char* s, size_t n) {
    pb_reader r;
    pb_record rec;
    int noval;
    r.s = s; r.n = n; r.pos = 0; r.bit0 = -1;
    for (;;) {
        int st = pb_read_record_skip(&r, &rec, &noval);
        if (st == PB_LONG) return -1;
        if (st == PB_FAIL) return 0;
        if (r.pos == r.n) return 1;
    }
}

/* the levels the walker keeps itself; a sub-message one level deeper is
 * handed to the Lua loop with its recursion (mode 0 below) */
#define PBW_MAXDEPTH 64

/* the stack slots of pbWalk: its arguments, the current
 * et.ProtoPrefix[dirName], then three per level */
enum {
    PBW_DATA = 1, PBW_DIRSTART, PBW_DIREND, PBW_DATAPOS, PBW_DIRINFO,
    PBW_TAGTBL, PBW_ET, PBW_DIRNAME, PBW_CB, PBW_PROTOPRE, PBW_LEVELS
};
#define PBW_SLOTS 3     /* per level: prefix, data string, dirInfo (both lazy) */
#define PBW_EXTRA 16    /* working slots: tag key, tag info, fields, call */

typedef struct {
    const unsigned char* s;     /* the level's data (inside argument 1) */
    size_t n;                   /* its length */
    lua_Integer pos, end;       /* upstream's Pos and $dirEnd */
    lua_Integer dataPos;        /* upstream's $dataPos */
    int slot;                   /* its first stack slot (the prefix) */
} pbw_level;

enum { PBW_SKIP, PBW_DELEGATE, PBW_RECURSE };

/* slot PBW_PROTOPRE = et.ProtoPrefix[dirName], nil when there is none (a
 * nil dirName is not used as a key: every record goes to Lua then) */
static void pbw_protopre(lua_State* L) {
    if (lua_isnil(L, PBW_DIRNAME)) {
        lua_pushnil(L);
    } else if (lua_getfield(L, PBW_ET, "ProtoPrefix") == LUA_TTABLE) {
        lua_pushvalue(L, PBW_DIRNAME);
        lua_gettable(L, -2);
        lua_remove(L, -2);
    } else {
        lua_pop(L, 1);
        lua_pushnil(L);
    }
    lua_replace(L, PBW_PROTOPRE);
}

/* pushes the string a .. b .. tostring(id) .. c (a, b: stack indices of
 * strings, b may be 0 for none; id >= 0; c may be NULL), as Lua's
 * concatenation of the integer id makes it */
static void pbw_concat(lua_State* L, int a, int b, lua_Integer id, const char* c) {
    char digits[24];
    size_t nd = 0, la, lb = 0;
    const char* sa = lua_tolstring(L, a, &la);
    const char* sb = b ? lua_tolstring(L, b, &lb) : NULL;
    luaL_Buffer buf;
    do { digits[sizeof(digits) - 1 - nd++] = (char)('0' + id % 10); id /= 10; } while (id);
    luaL_buffinit(L, &buf);
    luaL_addlstring(&buf, sa, la);
    if (sb) luaL_addlstring(&buf, sb, lb);
    luaL_addlstring(&buf, digits + sizeof(digits) - nd, nd);
    if (c) luaL_addstring(&buf, c);
    luaL_pushresult(&buf);
}

/* what ProcessRecord would do with the record rec of level c (read
 * natively): PBW_SKIP when it would do nothing but read it (its `next`
 * before any side effect), PBW_RECURSE for an Unknown sub-message it would
 * process (ProcessProtobuf with "$prefix$id-"), PBW_DELEGATE for
 * everything else. Only reads: the tag table and the tag info, as
 * ProcessRecord does. */
static int pbw_decide(lua_State* L, const pbw_level* c, const pb_record* rec) {
    const unsigned char* p = c->s + rec->start;
    int top = lua_gettop(L), act = PBW_DELEGATE, unk;
    size_t lpre, lpfx;
    if (lua_type(L, PBW_PROTOPRE) != LUA_TSTRING) return PBW_DELEGATE;
    /* $buff =~ /\.proto$/ ($ also before a final newline) */
    if (rec->type == 2 && rec->len >= 6 &&
        (memcmp(p + rec->len - 6, ".proto", 6) == 0 ||
         (rec->len >= 7 && memcmp(p + rec->len - 7, ".proto\n", 7) == 0)))
        return PBW_DELEGATE;
    /* $tag = "$$et{ProtoPrefix}{$dirName}$prefix$id"; $$tagTbl{$tag},
     * plus the port's number key of a bare field number */
    lua_tolstring(L, PBW_PROTOPRE, &lpre);
    lua_tolstring(L, c->slot, &lpfx);
    pbw_concat(L, PBW_PROTOPRE, c->slot, rec->id, NULL);
    if (lua_gettable(L, PBW_TAGTBL) == LUA_TNIL && lpre == 0 && lpfx == 0) {
        lua_pop(L, 1);
        lua_geti(L, PBW_TAGTBL, rec->id);
    }
    if (!lua_toboolean(L, -1)) {
        /* no tag info: `next unless $type == 2 or $unknown`, else AddTagToTable */
        act = rec->type == 2 ? PBW_DELEGATE : PBW_SKIP;
    } else if (lua_type(L, -1) == LUA_TTABLE) {
        lua_getfield(L, -1, "Unknown");
        unk = lua_toboolean(L, -1);
        lua_pop(L, 1);
        if (rec->type != 2) {
            act = unk ? PBW_SKIP : PBW_DELEGATE;
        } else if (unk) {
            int t = lua_getfield(L, -1, "IsProtobuf");
            int isPb = lua_toboolean(L, -1);
            lua_pop(L, 1);
            if (isPb) {
                /* recursion unless IsProtobuf fails (the flag is reset),
                 * the Lua reader is needed, or a Format or SubDirectory
                 * takes it elsewhere */
                if (pb_is_protobuf(p, rec->len) == 1) {
                    int fmt, sub;
                    lua_getfield(L, -1, "Format");
                    fmt = lua_toboolean(L, -1);
                    sub = lua_getfield(L, -2, "SubDirectory") != LUA_TNIL;
                    lua_pop(L, 2);
                    act = fmt || sub ? PBW_DELEGATE : PBW_RECURSE;
                }
            } else if (t == LUA_TNIL) {
                /* the flag is set when $buff =~ /[^\x20-\x7e]/ and IsProtobuf */
                size_t i;
                act = PBW_SKIP;
                for (i = 0; i < rec->len; i++) {
                    if (p[i] < 0x20 || p[i] > 0x7e) {
                        if (pb_is_protobuf(p, rec->len) != 0) act = PBW_DELEGATE;
                        break;
                    }
                }
            } else {
                act = PBW_SKIP;     /* IsProtobuf false: `next unless ... $unknown` */
            }
        }
    }
    lua_settop(L, top);
    return act;
}

/* pushes a level for the data s[0..n) with prefix (the string on top of
 * the stack, which becomes its first slot) */
static void pbw_push(lua_State* L, pbw_level* lv, int depth, const unsigned char* s,
                     size_t n, lua_Integer dataPos) {
    pbw_level* c = &lv[depth];
    if (!lua_checkstack(L, PBW_SLOTS + PBW_EXTRA)) luaL_error(L, "pbWalk: no stack space");
    c->slot = lua_gettop(L);
    lua_pushnil(L);                 /* data string, made when needed */
    lua_pushnil(L);                 /* dirInfo, likewise */
    c->s = s;
    c->n = n;
    c->pos = 0;
    c->end = (lua_Integer)n;
    c->dataPos = dataPos;
}

/* cb(dirInfo, data, dataPos, dirEnd, pos, prefix, depth, mode) for level c
 * (see util_pbWalk); leaves its two results on the stack */
static void pbw_call(lua_State* L, pbw_level* c, int depth, int mode) {
    if (lua_isnil(L, c->slot + 1)) {
        lua_pushlstring(L, (const char*)c->s, c->n);
        lua_replace(L, c->slot + 1);
    }
    if (lua_isnil(L, c->slot + 2)) {
        /* upstream's %subdir: ( DataPt => \$buff, DataPos => $addr, DirName => $dirName ) */
        lua_createtable(L, 0, 4);
        lua_pushvalue(L, c->slot + 1);
        lua_setfield(L, -2, "DataPt");
        lua_pushinteger(L, c->dataPos);
        lua_setfield(L, -2, "DataPos");
        lua_pushvalue(L, PBW_DIRNAME);
        lua_setfield(L, -2, "DirName");
        lua_replace(L, c->slot + 2);
    }
    lua_pushvalue(L, PBW_CB);
    lua_pushvalue(L, c->slot + 2);
    lua_pushvalue(L, c->slot + 1);
    lua_pushinteger(L, c->dataPos);
    lua_pushinteger(L, c->end);
    lua_pushinteger(L, c->pos);
    lua_pushvalue(L, c->slot);
    lua_pushinteger(L, depth);
    lua_pushinteger(L, mode);
    lua_call(L, 8, 2);
}

/* pbWalk(data, dirStart, dirEnd, dataPos, dirInfo, tagTbl, et, dirName, cb)
 * -> pos, bit0: the record loop of ProcessProtobuf (top level, prefix '')
 * over the string data from dirStart while Pos < dirEnd, sub-messages
 * included, iteratively with a stack of levels of its own. A record it
 * would only read is skipped here and an Unknown sub-message it would
 * process is entered here (see pbw_decide); every other record goes to
 *   cb(dirInfo, data, dataPos, dirEnd, pos, prefix, depth, mode)
 * -- the level's dirInfo (the argument at depth 0, a table as upstream's
 * %subdir below), its data, $dataPos, $dirEnd, the record's position, the
 * level's prefix and depth -- which processes it in Lua (ProcessRecord)
 * and returns false for upstream's `last` or the new Pos; mode 1: the
 * record was read here, and an Unknown sub-message is not processed by
 * Lua but announced with a second result, its prefix ("$prefix$id-"),
 * and entered here; mode 0: Lua processes a sub-message itself (a record
 * with a VarInt of 10+ bytes, and at PBW_MAXDEPTH); mode -1: Lua
 * processes the rest of the level from its dirInfo's Pos (after a mode-0
 * record left a Pos that is no integer). Returns the final Pos of the top
 * level and its Bit0 as far as set here (nil where Lua left them in
 * dirInfo). */
static int util_pbWalk(lua_State* L) {
    pbw_level lv[PBW_MAXDEPTH];
    int depth = 0, lastBit0 = -1, havePos = 1;
    size_t n;
    const unsigned char* s;
    lua_Integer dirStart, dirEnd, dataPos;
    luaL_checktype(L, PBW_DATA, LUA_TSTRING);
    s = (const unsigned char*)lua_tolstring(L, PBW_DATA, &n);
    dirStart = luaL_checkinteger(L, PBW_DIRSTART);
    dirEnd = luaL_checkinteger(L, PBW_DIREND);
    dataPos = luaL_checkinteger(L, PBW_DATAPOS);
    luaL_checktype(L, PBW_DIRINFO, LUA_TTABLE);
    luaL_checkany(L, PBW_DIRNAME);
    luaL_checktype(L, PBW_CB, LUA_TFUNCTION);
    luaL_argcheck(L, dirStart >= 0, PBW_DIRSTART, "negative position");
    lua_settop(L, PBW_CB);
    lua_pushnil(L);
    pbw_protopre(L);
    lua_pushliteral(L, "");
    pbw_push(L, lv, 0, s, n, dataPos);
    lua_pushvalue(L, PBW_DATA);
    lua_replace(L, lv[0].slot + 1);
    lua_pushvalue(L, PBW_DIRINFO);
    lua_replace(L, lv[0].slot + 2);
    lv[0].pos = dirStart;
    lv[0].end = dirEnd;
    for (;;) {
        pbw_level* c = &lv[depth];
        pb_reader r;
        pb_record rec;
        int st = PB_FAIL, noval, act = PBW_DELEGATE;
        if (c->pos >= c->end) {             /* `last if $pos >= $dirEnd` */
            if (depth == 0) break;
            lua_settop(L, c->slot - 1);
            depth--;
            continue;
        }
        if (c->pos <= (lua_Integer)c->n) {  /* (beyond: upstream's undef) */
            r.s = c->s; r.n = c->n; r.pos = (size_t)c->pos; r.bit0 = -1;
            st = pb_read_record_skip(&r, &rec, &noval);
            if (st == PB_OK) act = pbw_decide(L, c, &rec);
        }
        if (act == PBW_RECURSE && depth + 1 < PBW_MAXDEPTH) {
            c->pos = (lua_Integer)r.pos;
            if (depth == 0) lastBit0 = r.bit0;
            /* $addr = $dataPos + $$dirInfo{Pos} - length($buff) */
            pbw_concat(L, c->slot, 0, rec.id, "-");
            pbw_push(L, lv, depth + 1, c->s + rec.start, rec.len,
                     (lua_Integer)((lua_Unsigned)c->dataPos + r.pos - rec.len));
            depth++;
            continue;
        }
        if (act == PBW_SKIP) {
            c->pos = (lua_Integer)r.pos;
            if (depth == 0) lastBit0 = r.bit0;
            continue;
        }
        /* to Lua */
        pbw_call(L, c, depth, st == PB_OK && depth + 1 < PBW_MAXDEPTH ? 1 : 0);
        if (depth == 0) lastBit0 = -1;
        pbw_protopre(L);                    /* a .proto record changes it */
        if (lua_isinteger(L, -2)) {
            c->pos = lua_tointeger(L, -2);
            if (!lua_isnil(L, -1)) {        /* the sub-message of a mode-1 record */
                if (lua_type(L, -1) != LUA_TSTRING || st != PB_OK || depth + 1 >= PBW_MAXDEPTH ||
                    rec.type != 2 || c->pos != (lua_Integer)r.pos)
                    return luaL_error(L, "pbWalk: unexpected sub-message from the callback");
                lua_remove(L, -2);
                pbw_push(L, lv, depth + 1, c->s + rec.start, rec.len,
                         (lua_Integer)((lua_Unsigned)c->dataPos + r.pos - rec.len));
                depth++;
                continue;
            }
            lua_pop(L, 2);
            continue;
        }
        if (lua_type(L, -2) == LUA_TNUMBER) {   /* a Pos that is no integer */
            lua_pop(L, 2);
            pbw_call(L, c, depth, -1);
            pbw_protopre(L);
        } else if (lua_type(L, -2) != LUA_TBOOLEAN || lua_toboolean(L, -2)) {
            return luaL_error(L, "pbWalk: unexpected result from the callback");
        }
        /* `last` (or the rest done in Lua): the level ends */
        if (depth == 0) { havePos = 0; break; }
        lua_settop(L, c->slot - 1);
        depth--;
    }
    if (havePos) lua_pushinteger(L, lv[0].pos); else lua_pushnil(L);
    if (lastBit0 < 0) lua_pushnil(L); else lua_pushinteger(L, lastBit0);
    return 2;
}

/* ---- HDRP --------------------------------------------------------------- */

/* hdrpDecrypt(data) -> string: see the header. uint64_t keeps the
 * arithmetic of upstream's `& 0xffffffffffffffff` (unsigned wraparound,
 * logical shifts by less than 64 bits). */
static int util_hdrpDecrypt(lua_State* L) {
    size_t n, i;
    const unsigned char* s = util_bytes_arg(L, 1, &n);
    uint64_t key = UINT64_C(0x2515606b4a7791cd);
    luaL_Buffer b;
    unsigned char* out;
    luaL_buffinit(L, &b);
    out = (unsigned char*)luaL_prepbuffsize(&b, n);
    for (i = 0; i < n; i += 8) {
        size_t j, m = n - i < 8 ? n - i : 8;
        key ^= key >> 12;
        key ^= key << 25;
        key ^= key >> 27;
        key *= UINT64_C(0x2545f4914f6cdd1d);
        for (j = 0; j < m; j++) out[i + j] = (unsigned char)(s[i + j] ^ (unsigned char)(key >> (8 * j)));
    }
    luaL_addsize(&b, n);
    luaL_pushresult(&b);
    return 1;
}

/* ---- gmtime64 ----------------------------------------------------------- */

/* The calendar of Perl_gmtime64_r (time64.c), as static const tables. */
static const int t64_days_in_month[2][12] = {
    { 31, 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31 },
    { 31, 29, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31 },
};
static const int t64_julian_days_by_month[2][12] = {
    { 0, 31, 59, 90, 120, 151, 181, 212, 243, 273, 304, 334 },
    { 0, 31, 60, 91, 121, 152, 182, 213, 244, 274, 305, 335 },
};
static const int t64_length_of_year[2] = { 365, 366 };
#define T64_YEARS_IN_GREGORIAN_CYCLE 400
#define T64_DAYS_IN_GREGORIAN_CYCLE ((365 * 400) + 100 - 4 + 1)
/* days since the epoch on Jan 1st, 2008 GMT, and that year as a tm_year */
#define T64_CHEAT_DAYS (1199145600 / 24 / 60 / 60)
#define T64_CHEAT_YEARS 108
/* the bounds of pp_gmtime (TIME_LOWER_BOUND/UPPER_BOUND, pp_sys.c) */
#define T64_TIME_LOWER_BOUND (-67768100567755200.0)
#define T64_TIME_UPPER_BOUND 67767976233316800.0

/* IS_LEAP(n) of a tm_year n (years since 1900): 1 or 0 */
static int t64_is_leap(int64_t n) {
    int64_t y = n + 1900;
    return (y % 400 == 0) || (y % 4 == 0 && y % 100 != 0);
}

/* C's 32-bit int arithmetic on the year (two's-complement wraparound, the
 * port's T64.i32), computed in uint64_t, whose wraparound is defined */
static int64_t t64_i32(int64_t v) {
    return (int64_t)(((uint64_t)v + UINT64_C(0x80000000)) & UINT64_C(0xffffffff)) - INT64_C(0x80000000);
}

/* floor and ceil of a double x with |x| < 2^63, and the (int) cast of
 * fmod(x, y) for a positive integer y, all without the C math library
 * (which a module cannot count on being linked): the conversion to int64_t
 * truncates toward zero (C99 6.3.1.4); a double of 2^52 or more is
 * integral already. (int)fmod(x, y) is trunc(x - n*y) with n = trunc(x/y),
 * i.e. trunc(x) - n*y, and n = trunc(trunc(x)/y): C's integer remainder
 * of trunc(x). */
static double t64_floor(double x) {
    double t = (double)(int64_t)x;
    return t > x ? t - 1 : t;
}
static double t64_ceil(double x) {
    double t = (double)(int64_t)x;
    return t < x ? t + 1 : t;
}
static int64_t t64_imod(double x, int64_t y) {
    return (int64_t)x % y;
}

/* gmtime64(time) -> sec, min, hour, mday, mon, year, wday, yday: see the
 * header. Statement for statement Perl_gmtime64_r as the port had it in
 * Lua (the former T64.gmtime64_r of perl.lua, kept as the reference in
 * test_util.lua), in doubles as there, with floor/ceil/fmod as above;
 * the (int64_t) casts truncate toward zero like C's (int) and, within the
 * bounds, stay far inside int64_t. */
static int util_gmtime64(lua_State* L) {
    double time = luaL_checknumber(L, 1);
    int64_t year = 70;
    int64_t v_tm_sec, v_tm_min, v_tm_hour, v_tm_wday, v_tm_mon, cycles;
    double v_tm_tday, m;
    int leap;
    luaL_argcheck(L, time >= T64_TIME_LOWER_BOUND && time <= T64_TIME_UPPER_BOUND, 1,
                  "time out of bounds");

    v_tm_sec = t64_imod(time, 60);
    time = time >= 0 ? t64_floor(time / 60.0) : t64_ceil(time / 60.0);
    v_tm_min = t64_imod(time, 60);
    time = time >= 0 ? t64_floor(time / 60.0) : t64_ceil(time / 60.0);
    v_tm_hour = t64_imod(time, 24);
    time = time >= 0 ? t64_floor(time / 24.0) : t64_ceil(time / 24.0);
    v_tm_tday = time;

    /* WRAP (v_tm_sec, v_tm_min, 60) etc. */
    if (v_tm_sec < 0) { v_tm_min--; v_tm_sec += 60; }
    if (v_tm_min < 0) { v_tm_hour--; v_tm_min += 60; }
    if (v_tm_hour < 0) { v_tm_tday -= 1; v_tm_hour += 24; }

    v_tm_wday = t64_imod(v_tm_tday + 4.0, 7);
    if (v_tm_wday < 0) v_tm_wday += 7;
    m = v_tm_tday;

    if (m >= T64_CHEAT_DAYS) {
        year = T64_CHEAT_YEARS;
        m -= T64_CHEAT_DAYS;
    }

    if (m >= 0) {
        /* Gregorian cycles, this is huge optimization for distant times */
        cycles = (int64_t)t64_floor(m / (double)T64_DAYS_IN_GREGORIAN_CYCLE);
        if (cycles != 0) {
            m -= (double)cycles * (double)T64_DAYS_IN_GREGORIAN_CYCLE;
            year = t64_i32(year + cycles * T64_YEARS_IN_GREGORIAN_CYCLE);
        }

        /* Years */
        leap = t64_is_leap(year);
        while (m >= t64_length_of_year[leap]) {
            m -= t64_length_of_year[leap];
            year++;
            leap = t64_is_leap(year);
        }

        /* Months */
        v_tm_mon = 0;
        while (m >= t64_days_in_month[leap][v_tm_mon]) {
            m -= t64_days_in_month[leap][v_tm_mon];
            v_tm_mon++;
        }
    } else {
        year--;

        /* Gregorian cycles */
        cycles = (int64_t)t64_ceil((m / (double)T64_DAYS_IN_GREGORIAN_CYCLE) + 1);
        if (cycles != 0) {
            m -= (double)cycles * (double)T64_DAYS_IN_GREGORIAN_CYCLE;
            year = t64_i32(year + cycles * T64_YEARS_IN_GREGORIAN_CYCLE);
        }

        /* Years */
        leap = t64_is_leap(year);
        while (m < -t64_length_of_year[leap]) {
            m += t64_length_of_year[leap];
            year--;
            leap = t64_is_leap(year);
        }

        /* Months */
        v_tm_mon = 11;
        while (m < -t64_days_in_month[leap][v_tm_mon]) {
            m += t64_days_in_month[leap][v_tm_mon];
            v_tm_mon--;
        }
        m += t64_days_in_month[leap][v_tm_mon];
    }

    /* At this point m is less than a year so casting to an int is safe */
    lua_pushinteger(L, (lua_Integer)v_tm_sec);
    lua_pushinteger(L, (lua_Integer)v_tm_min);
    lua_pushinteger(L, (lua_Integer)v_tm_hour);
    lua_pushinteger(L, (lua_Integer)((int64_t)m + 1));
    lua_pushinteger(L, (lua_Integer)v_tm_mon);
    lua_pushinteger(L, (lua_Integer)year);
    lua_pushinteger(L, (lua_Integer)v_tm_wday);
    lua_pushinteger(L, (lua_Integer)(t64_julian_days_by_month[leap][v_tm_mon] + (int64_t)m));
    return 8;
}

/* packU(...) -> string or nil: see the header. perl.pack calls it for the
 * templates 'U*' and 'C0U*' before it collects its arguments in a table;
 * XMP's pack('C0U*', unpack('n*', $buff)) converts a whole UTF-16 packet,
 * one value per character. The bytes are those of Lua's utf8.char (lax
 * UTF-8 up to six bytes, as luaO_utf8esc), which the Lua path produces for
 * the same values. Any argument that is not an integer (subtype) within
 * 0..0x7FFFFFFF -- a float, a string, nil -- returns nil without output:
 * the Lua path then numifies and warns as Perl does. No state. */
static int util_packU(lua_State* L) {
    int n = lua_gettop(L), i;
    luaL_Buffer b;
    for (i = 1; i <= n; i++) {
        lua_Integer v;
        if (!lua_isinteger(L, i)) break;
        v = lua_tointeger(L, i);
        if (v < 0 || v > 0x7FFFFFFF) break;
    }
    if (i <= n) {
        lua_pushnil(L);
        return 1;
    }
    luaL_buffinit(L, &b);
    for (i = 1; i <= n; i++) {
        unsigned long x = (unsigned long)lua_tointeger(L, i);
        if (x < 0x80) {
            luaL_addchar(&b, (char)x);
        } else {
            /* as luaO_utf8esc: continuation bytes from the end, then the
             * first byte with as many leading ones as the sequence has
             * bytes */
            char buf[8];
            int len = 1;
            unsigned int mfb = 0x3f;            /* max that fits in the first byte */
            do {
                buf[8 - (len++)] = (char)(0x80 | (x & 0x3f));
                x >>= 6;
                mfb >>= 1;
            } while (x > mfb);
            buf[8 - len] = (char)((~mfb << 1) | x);
            luaL_addlstring(&b, buf + 8 - len, (size_t)len);
        }
    }
    luaL_pushresult(&b);
    return 1;
}

/* truthy(v) -> boolean: see the header; perl.lua sets perl.truthy to it,
 * so the ported modules' `local truthy = perl.truthy` bind this function.
 * Exactly the Lua version it replaced:
 *   v == nil or v == false or v == 0 or v == '0' or v == '' -> false
 *   isCarray(v) (getmetatable(v) == 'carray') -> n = v:len();
 *     n > 1 or (n == 1 and v:get(1) ~= 48)
 *   else true.
 * v == 0 holds for the integer 0 and for 0.0 and -0.0, not for NaN (C's
 * comparison of doubles agrees). A carray of one-byte elements (what the
 * port makes) is read through its C API; any other carray, and a userdata
 * whose carray C API is missing or of another version, takes the Lua
 * version's path itself: the metatable check of getmetatable() and the
 * methods len/get called through the userdata's __index. No state. */
static int util_truthy(lua_State* L) {
    int r = 1;
    switch (lua_type(L, 1)) {
    case LUA_TNONE: case LUA_TNIL:
        r = 0;
        break;
    case LUA_TBOOLEAN:
        r = lua_toboolean(L, 1);
        break;
    case LUA_TNUMBER:
        if (lua_isinteger(L, 1)) r = lua_tointeger(L, 1) != 0;
        else r = lua_tonumber(L, 1) != 0.0;
        break;
    case LUA_TSTRING: {
        size_t n;
        const char* s = lua_tolstring(L, 1, &n);
        r = !(n == 0 || (n == 1 && s[0] == '0'));
        break;
    }
    case LUA_TUSERDATA: {
        const carray_capi* capi = carray_get_capi(L, 1, NULL);
        if (capi) {
            carray_info info;
            const carray* a = capi->toReadableCarray(L, 1, &info);
            if (a && info.elementSize == 1) {
                size_t n = info.elementCount;
                r = n > 1 || (n == 1 && *(const unsigned char*)capi->getReadableElementPtr(a, 0, 1) != 48);
                break;
            }
        }
        /* the Lua version's path: getmetatable(v) == 'carray' */
        if (luaL_getmetafield(L, 1, "__metatable") == LUA_TSTRING) {
            size_t mn;
            const char* m = lua_tolstring(L, -1, &mn);
            int isCarray = mn == 6 && memcmp(m, "carray", 6) == 0;
            lua_pop(L, 1);
            if (isCarray) {
                lua_settop(L, 1);
                lua_getfield(L, 1, "len");          /* v:len() -> 2 */
                lua_pushvalue(L, 1);
                lua_call(L, 1, 1);
                lua_pushinteger(L, 1);              /* 3 */
                if (lua_compare(L, 3, 2, LUA_OPLT)) {
                    r = 1;
                } else if (lua_compare(L, 2, 3, LUA_OPEQ)) {
                    lua_getfield(L, 1, "get");      /* v:get(1) -> 4 */
                    lua_pushvalue(L, 1);
                    lua_pushinteger(L, 1);
                    lua_call(L, 2, 1);
                    lua_pushinteger(L, 48);         /* 5 */
                    r = !lua_compare(L, 4, 5, LUA_OPEQ);
                } else {
                    r = 0;
                }
            }
        } else {
            lua_settop(L, 1);
        }
        break;
    }
    default:
        break;
    }
    lua_pushboolean(L, r);
    return 1;
}

/*------------------------------------------------------------------------------
 * Facade fast paths (see the header): each factory takes the facade's Lua
 * function (and the facade's own tables and lpcre functions the Lua function
 * uses) and returns a C closure with them as upvalues. The closure handles
 * the common arguments itself and hands every other call to the Lua
 * function, unchanged, with all of its arguments, returning all of its
 * results (util_fallback) -- so warnings, errors, the carray, number and
 * undef subjects stay in one place, the Lua version. The upvalues are never
 * written: no state.
 *----------------------------------------------------------------------------*/

/* Call upvalue 1 (the Lua version) with the arguments, return its results. */
static int util_fallback(lua_State* L) {
    int top = lua_gettop(L);
    lua_pushvalue(L, lua_upvalueindex(1));
    lua_insert(L, 1);
    lua_call(L, top, LUA_MULTRET);
    return lua_gettop(L);
}

/* The C closure of f with the n arguments (checked: argument 1 the Lua
 * fallback, then the types in types[]) as its upvalues. */
static int util_make(lua_State* L, lua_CFunction f, int n, const int* types) {
    int i;
    for (i = 1; i <= n; i++) luaL_checktype(L, i, types[i - 1]);
    lua_settop(L, n);
    lua_pushcclosure(L, f, n);
    return 1;
}

/* An offset/length/position argument the fast paths take: an integer
 * (subtype) of at most 2^62 in magnitude, so that no sum of two of them and
 * a string length overflows. */
#define UTIL_LIM (((lua_Integer)1) << 62)
static int util_small_int(lua_State* L, int idx, lua_Integer* v) {
    if (!lua_isinteger(L, idx)) return 0;
    *v = lua_tointeger(L, idx);
    return *v > -UTIL_LIM && *v < UTIL_LIM;
}

/* Perl_translate_substr_offsets, as substrRange of perl/core.lua: the
 * 0-based start and the length of the part of a string of n bytes that
 * substr(STR, off[, len]) takes -> 1, or 0 when it lies wholly outside
 * (Perl's "substr outside of string"). */
static int util_substr_range(lua_Integer n, lua_Integer off, int haveLen, lua_Integer len,
                             lua_Integer* start, lua_Integer* count) {
    lua_Integer pos1 = off, pos2;
    int p1neg = 0, p2neg = 0;
    if (pos1 < 0) {
        if (n > 0) pos1 += n;
        p1neg = pos1 < 0;
    }
    if (!p1neg && pos1 > n) return 0;
    if (haveLen) {
        if (len < 0) {
            pos2 = n + len;
            p2neg = pos2 < 0;
        } else if (p1neg) {
            pos2 = pos1 + len;
            p2neg = pos2 < 0;
        } else {
            pos2 = (len > n - pos1) ? n : pos1 + len;
        }
    } else {
        pos2 = n;
    }
    if (p2neg) {
        if (p1neg) return 0;
        pos2 = 0;
    } else if (p1neg) {
        pos1 = 0;
    }
    if (pos2 < pos1) pos2 = pos1;
    if (pos2 > n) pos2 = n;
    *start = pos1;
    *count = pos2 - pos1;
    return 1;
}

/* perl.substr(s, off, len, repl) of a byte carray s (writable) and a
 * string repl, off and len (absent or nil) as util_substr_fast takes them:
 * the replacement branch of the Lua version -- off and the end clamped to
 * the data, nothing taken where the end is before off (repl inserted
 * there), else the part returned and replaced (overwritten in place when
 * repl has its length). Returns 0 for a call the Lua version takes. */
static int util_substr_carray_repl(lua_State* L, int haveLen, lua_Integer off, lua_Integer len) {
    const carray_capi* capi = carray_get_capi(L, 1, NULL);
    carray_info info;
    carray* arr;
    unsigned char* p;
    size_t rl;
    const char* r;
    lua_Integer n, a, b;
    if (!capi || lua_type(L, 4) != LUA_TSTRING) return 0;
    arr = capi->toWritableCarray(L, 1, &info);
    if (!arr || info.elementSize != 1 || (lua_Integer)info.elementCount >= UTIL_LIM) return 0;
    r = lua_tolstring(L, 4, &rl);
    n = (lua_Integer)info.elementCount;
    if (off < 0) off = n + off;
    if (off < 0) off = 0; else if (off > n) off = n;
    a = off;
    if (!haveLen) b = n - 1;
    else if (len < 0) b = n + len - 1;
    else b = a + len - 1;
    if (b >= n) b = n - 1;
    if (b < a) {
        if (rl > 0) {
            p = (unsigned char*)capi->insertElements(arr, (size_t)a, rl, 0);
            if (!p) return luaL_error(L, "carray: cannot insert");
            memcpy(p, r, rl);
        }
        lua_pushliteral(L, "");
        return 1;
    }
    p = (unsigned char*)capi->getWritableElementPtr(arr, (size_t)a, (size_t)(b - a + 1));
    lua_pushlstring(L, (const char*)p, (size_t)(b - a + 1));
    if ((lua_Integer)rl == b - a + 1) {
        memcpy(p, r, rl);
    } else {
        capi->removeElements(arr, (size_t)a, (size_t)(b - a + 1), 0);
        if (rl > 0) {
            p = (unsigned char*)capi->insertElements(arr, (size_t)a, rl, 0);
            if (!p) return luaL_error(L, "carray: cannot insert");
            memcpy(p, r, rl);
        }
    }
    return 1;
}

/* perl.substr(s, off[, len[, repl]]): integer off and len (len absent or
 * nil); a string s without replacement, within the string; a byte carray
 * s without replacement, within its data, or with a string replacement
 * (util_substr_carray_repl). */
static int util_substr_fast(lua_State* L) {
    int top = lua_gettop(L), haveLen;
    size_t n;
    const char* s;
    lua_Integer off, len = 0, a, l;
    int t1 = lua_type(L, 1);
    if (top < 2 || top > 4 || (t1 != LUA_TSTRING && t1 != LUA_TUSERDATA) || !util_small_int(L, 2, &off)) {
        return util_fallback(L);
    }
    haveLen = top >= 3 && !lua_isnil(L, 3);
    if (haveLen && !util_small_int(L, 3, &len)) return util_fallback(L);
    if (t1 == LUA_TUSERDATA) {
        const carray_capi* capi;
        carray_info info;
        const carray* arr;
        if (top == 4 && !lua_isnil(L, 4)) {
            int r = util_substr_carray_repl(L, haveLen, off, len);
            return r ? r : util_fallback(L);
        }
        capi = carray_get_capi(L, 1, NULL);
        arr = capi ? capi->toReadableCarray(L, 1, &info) : NULL;
        if (!arr || info.elementSize != 1 || (lua_Integer)info.elementCount >= UTIL_LIM
            || !util_substr_range((lua_Integer)info.elementCount, off, haveLen, len, &a, &l)) {
            return util_fallback(L);
        }
        if (l == 0) lua_pushliteral(L, "");
        else lua_pushlstring(L, (const char*)capi->getReadableElementPtr(arr, (size_t)a, (size_t)l), (size_t)l);
        return 1;
    }
    if (top == 4 && !lua_isnil(L, 4)) return util_fallback(L);
    s = lua_tolstring(L, 1, &n);
    if ((lua_Integer)n >= UTIL_LIM || !util_substr_range((lua_Integer)n, off, haveLen, len, &a, &l)) {
        return util_fallback(L);
    }
    lua_pushlstring(L, s + a, (size_t)l);
    return 1;
}

/* perl.int(v): an integer v -> v; a float strictly between -2^63 and 2^63
 * (not NaN) -> truncated toward zero, an integer (the Lua version's floor
 * of one >= 0 and ceil below); a string of 1 to 18 ASCII digits -> its value
 * (no sign, no white space: what numStr reads as the integer it is, without
 * the warning check). */
static int util_int_fast(lua_State* L) {
    if (lua_gettop(L) == 1) {
        int t = lua_type(L, 1);
        if (t == LUA_TNUMBER && lua_isinteger(L, 1)) return 1;
        if (t == LUA_TNUMBER) {
            /* a float strictly between -2^63 and 2^63 (not NaN): floor for
             * one >= 0, ceil below, both an integer there (math.floor/ceil);
             * -2^63 itself, the UV range and Inf go to Lua */
            lua_Number f = lua_tonumber(L, 1);
            if (f > -9223372036854775808.0 && f < 9223372036854775808.0) {
                lua_pushinteger(L, (lua_Integer)f);
                return 1;
            }
        }
        if (t == LUA_TSTRING) {
            size_t n, i;
            const char* s = lua_tolstring(L, 1, &n);
            if (n >= 1 && n <= 18) {
                lua_Integer v = 0;
                for (i = 0; i < n && s[i] >= '0' && s[i] <= '9'; i++) v = v * 10 + (s[i] - '0');
                if (i == n) {
                    lua_pushinteger(L, v);
                    return 1;
                }
            }
        }
    }
    return util_fallback(L);
}

/* perl.grep(pat, list): a string pat and a table list -> a new table of
 * the elements list[1 .. #list] (read as Lua reads them) for which
 * lpcre.test(str(element), pat, 1) (upvalues 2 and 3; a string element
 * as it is) is true -- doIsMatch's boolean, whatever the groups. */
static int util_grep_fast(lua_State* L) {
    lua_Integer n, i, k = 0;
    if (lua_gettop(L) != 2 || lua_type(L, 1) != LUA_TSTRING || lua_type(L, 2) != LUA_TTABLE) {
        return util_fallback(L);
    }
    n = luaL_len(L, 2);
    lua_createtable(L, 0, 0);                       /* 3: out */
    for (i = 1; i <= n; i++) {
        int hit;
        lua_geti(L, 2, i);                          /* 4: element */
        lua_pushvalue(L, lua_upvalueindex(2));      /* test */
        if (lua_type(L, 4) == LUA_TSTRING) {
            lua_pushvalue(L, 4);
        } else {
            lua_pushvalue(L, lua_upvalueindex(3));  /* str(element) */
            lua_pushvalue(L, 4);
            lua_call(L, 1, 1);
        }
        lua_pushvalue(L, 1);
        lua_pushinteger(L, 1);
        lua_call(L, 3, 1);
        hit = lua_toboolean(L, -1);
        lua_pop(L, 1);
        if (hit) lua_rawseti(L, 3, ++k);
        else lua_pop(L, 1);
    }
    return 1;
}

/* perl.join(sep, list): a string sep and a table list without a metatable
 * whose elements 1 .. #list are strings or integers (an integer as its
 * decimal digits, as perl.str) -> the elements joined with sep. */
static int util_join_fast(lua_State* L) {
    lua_Integer n, i;
    luaL_Buffer b;
    if (lua_gettop(L) != 2 || lua_type(L, 1) != LUA_TSTRING || lua_type(L, 2) != LUA_TTABLE ||
        lua_getmetatable(L, 2)) {
        return util_fallback(L);
    }
    n = (lua_Integer)lua_rawlen(L, 2);
    for (i = 1; i <= n; i++) {
        int t = lua_rawgeti(L, 2, i);
        int ok = t == LUA_TSTRING || (t == LUA_TNUMBER && lua_isinteger(L, -1));
        lua_pop(L, 1);
        if (!ok) return util_fallback(L);
    }
    luaL_buffinit(L, &b);
    for (i = 1; i <= n; i++) {
        if (i > 1) {
            size_t sl;
            const char* sp = lua_tolstring(L, 1, &sl);
            luaL_addlstring(&b, sp, sl);
        }
        if (lua_rawgeti(L, 2, i) == LUA_TSTRING) {
            luaL_addvalue(&b);
        } else {
            lua_Integer v = lua_tointeger(L, -1);
            lua_pop(L, 1);
            lua_pushfstring(L, "%I", (LUAI_UACINT)v);
            luaL_addvalue(&b);
        }
    }
    luaL_pushresult(&b);
    return 1;
}

/* perl.length(x): a string, a carray of bytes (its element count, as
 * v:len()), or undef (nil, also no argument) -> nil. */
static int util_length_fast(lua_State* L) {
    switch (lua_type(L, 1)) {
    case LUA_TSTRING:
        lua_pushinteger(L, (lua_Integer)lua_rawlen(L, 1));
        return 1;
    case LUA_TNONE: case LUA_TNIL:
        lua_pushnil(L);
        return 1;
    case LUA_TUSERDATA: {
        /* a carray of bytes: its element count, as v:len() */
        const carray_capi* capi = carray_get_capi(L, 1, NULL);
        if (capi) {
            carray_info info;
            if (capi->toReadableCarray(L, 1, &info) && info.elementSize == 1) {
                lua_pushinteger(L, (lua_Integer)info.elementCount);
                return 1;
            }
        }
        return util_fallback(L);
    }
    default:
        return util_fallback(L);
    }
}

/* perl.str(v): a string (itself), an integer (its decimal digits, as
 * string.format('%d')), undef and false (''), true ('1'). */
static int util_str_fast(lua_State* L) {
    switch (lua_type(L, 1)) {
    case LUA_TSTRING:
        lua_settop(L, 1);
        return 1;
    case LUA_TNUMBER:
        if (!lua_isinteger(L, 1)) return util_fallback(L);
        lua_pushfstring(L, "%I", (LUAI_UACINT)lua_tointeger(L, 1));
        return 1;
    case LUA_TNONE: case LUA_TNIL:
        lua_pushliteral(L, "");
        return 1;
    case LUA_TBOOLEAN:
        if (lua_toboolean(L, 1)) lua_pushliteral(L, "1");
        else lua_pushliteral(L, "");
        return 1;
    default:
        return util_fallback(L);
    }
}

/* perl.lc(s): a string, its ASCII letters A-Z lower-cased (and nothing
 * else, whatever the locale); without one the string itself. */
static int util_lc_fast(lua_State* L) {
    size_t n, i;
    const char* s;
    luaL_Buffer b;
    char* p;
    if (lua_type(L, 1) != LUA_TSTRING) return util_fallback(L);
    s = lua_tolstring(L, 1, &n);
    for (i = 0; i < n && !(s[i] >= 'A' && s[i] <= 'Z'); i++) {}
    if (i == n) {
        lua_settop(L, 1);
        return 1;
    }
    p = luaL_buffinitsize(L, &b, n);
    memcpy(p, s, n);
    for (; i < n; i++) {
        if (p[i] >= 'A' && p[i] <= 'Z') p[i] = (char)(p[i] + ('a' - 'A'));
    }
    luaL_pushresultsize(&b, n);
    return 1;
}

/* perl.ref(v): anything but a table -- 'CODE' for a function, 'GLOB' for
 * a file handle (what io.type() knows: the userdata of LUA_FILEHANDLE),
 * '' for the rest. */
static int util_ref_fast(lua_State* L) {
    switch (lua_type(L, 1)) {
    case LUA_TTABLE:
        return util_fallback(L);
    case LUA_TFUNCTION:
        lua_pushliteral(L, "CODE");
        return 1;
    case LUA_TUSERDATA:
        if (luaL_testudata(L, 1, LUA_FILEHANDLE)) {
            lua_pushliteral(L, "GLOB");
            return 1;
        }
        lua_pushliteral(L, "");
        return 1;
    default:
        lua_pushliteral(L, "");
        return 1;
    }
}

/* The 0-based pos argument of a match at idx: none or nil (0) or a
 * non-negative integer -> 1 and *pos, else 0. */
static int util_match_pos(lua_State* L, int idx, lua_Integer* pos) {
    *pos = 0;
    if (lua_isnoneornil(L, idx)) return 1;
    return util_small_int(L, idx, pos) && *pos >= 0;
}

/* A subject the match fast paths take as it is: a string, or a carray of
 * one-byte elements (the Lua versions hand a carray to lpcre unchanged). */
static int util_match_subject(lua_State* L, int idx) {
    int t = lua_type(L, idx);
    if (t == LUA_TSTRING) return 1;
    if (t == LUA_TUSERDATA) {
        const carray_capi* capi = carray_get_capi(L, idx, NULL);
        if (capi) {
            carray_info info;
            const carray* a = capi->toReadableCarray(L, idx, &info);
            return a && info.elementSize == 1;
        }
    }
    return 0;
}

/* perl.matches(s, pat[, pos]): a string or byte carray s ->
 * lpcre.matchpos(s, pat, pos + 1) (upvalue 2), all of its results. */
static int util_matches_fast(lua_State* L) {
    int top = lua_gettop(L);
    lua_Integer pos;
    if (top < 2 || top > 3 || !util_match_subject(L, 1) || !util_match_pos(L, 3, &pos)) {
        return util_fallback(L);
    }
    lua_settop(L, 2);
    lua_pushvalue(L, lua_upvalueindex(2));
    lua_insert(L, 1);
    lua_pushinteger(L, pos + 1);
    lua_call(L, 3, LUA_MULTRET);
    return lua_gettop(L);
}

/* perl.isMatch(s, pat[, pos]): a string or byte carray s. NCAPT[pat]
 * (upvalue 2, its __index counts the groups) == 0 -> lpcre.test(s, pat,
 * pos + 1) (upvalue 3); else lpcre.find (upvalue 4): false without a match,
 * otherwise true and the captures (the results after start and end). */
static int util_ismatch_fast(lua_State* L) {
    int top = lua_gettop(L), noGroups;
    lua_Integer pos;
    if (top < 2 || top > 3 || !util_match_subject(L, 1) || !util_match_pos(L, 3, &pos)) {
        return util_fallback(L);
    }
    lua_settop(L, 2);
    lua_pushvalue(L, 2);
    lua_gettable(L, lua_upvalueindex(2));
    noGroups = lua_isinteger(L, 3) && lua_tointeger(L, 3) == 0;
    lua_pop(L, 1);
    lua_pushvalue(L, lua_upvalueindex(noGroups ? 3 : 4));
    lua_insert(L, 1);
    lua_pushinteger(L, pos + 1);
    lua_call(L, 3, LUA_MULTRET);
    if (noGroups) return lua_gettop(L);
    if (lua_gettop(L) == 0 || !lua_toboolean(L, 1)) {
        lua_pushboolean(L, 0);
        return 1;
    }
    lua_settop(L, lua_gettop(L) < 2 ? 2 : lua_gettop(L));
    lua_pushboolean(L, 1);
    lua_replace(L, 2);
    return lua_gettop(L) - 1;
}

/* perl.subst(s, pat, repl[, flag]): a string s, a string repl already in
 * REPL_CACHE (upvalue 2: the Perl replacement -> lpcre's), flag absent, nil
 * or 'g' -> the first result of lpcre.gsub(s, pat, repl') (upvalue 3), with
 * a limit of 1 without 'g'. */
static int util_subst_fast(lua_State* L) {
    int top = lua_gettop(L), g = 0;
    if (top >= 4 && !lua_isnil(L, 4)) {
        size_t fl;
        const char* f = lua_type(L, 4) == LUA_TSTRING ? lua_tolstring(L, 4, &fl) : NULL;
        if (!(f && fl == 1 && f[0] == 'g')) {
            /* the Lua version's error(..., 3) names the caller of perl.subst,
             * which is this function's caller here (level 2), not this C
             * function -- so the error is raised here, the same message */
            luaL_where(L, 2);
            lua_pushliteral(L, "perl.subst: unsupported flag ");
            luaL_tolstring(L, 4, NULL);
            lua_concat(L, 3);
            return lua_error(L);
        }
        g = 1;
    }
    if (top < 3 || top > 4 || lua_type(L, 1) != LUA_TSTRING || lua_type(L, 3) != LUA_TSTRING) {
        return util_fallback(L);
    }
    lua_pushvalue(L, 3);
    if (lua_rawget(L, lua_upvalueindex(2)) != LUA_TSTRING) {
        lua_pop(L, 1);
        return util_fallback(L);
    }
    lua_replace(L, 3);
    lua_settop(L, 3);
    lua_pushvalue(L, lua_upvalueindex(3));
    lua_insert(L, 1);
    if (!g) lua_pushinteger(L, 1);
    lua_call(L, g ? 3 : 4, 1);
    return 1;
}

static const int util_types_f[] = { LUA_TFUNCTION, LUA_TFUNCTION };
static const int util_types_ttf[] = { LUA_TFUNCTION, LUA_TTABLE, LUA_TFUNCTION, LUA_TFUNCTION };
static int util_substr(lua_State* L) { return util_make(L, util_substr_fast, 1, util_types_f); }
static int util_length(lua_State* L) { return util_make(L, util_length_fast, 1, util_types_f); }
static int util_join(lua_State* L) { return util_make(L, util_join_fast, 1, util_types_f); }
static int util_str(lua_State* L) { return util_make(L, util_str_fast, 1, util_types_f); }
static int util_lc(lua_State* L) { return util_make(L, util_lc_fast, 1, util_types_f); }
static int util_ref(lua_State* L) { return util_make(L, util_ref_fast, 1, util_types_f); }
static int util_int(lua_State* L) { return util_make(L, util_int_fast, 1, util_types_f); }
static const int util_types_fff[] = { LUA_TFUNCTION, LUA_TFUNCTION, LUA_TFUNCTION };
static int util_grep(lua_State* L) { return util_make(L, util_grep_fast, 3, util_types_fff); }
static int util_matches(lua_State* L) { return util_make(L, util_matches_fast, 2, util_types_f); }
static int util_isMatch(lua_State* L) { return util_make(L, util_ismatch_fast, 4, util_types_ttf); }
static int util_subst(lua_State* L) { return util_make(L, util_subst_fast, 3, util_types_ttf); }

/* unpackInts(s, pos, count, size, big) -> count integers: see the header.
 * The checks are the caller's guarantee (pack.lua's reader for 'n*' & Co.);
 * a violation is an argument error. */
static int util_unpackInts(lua_State* L) {
    size_t n;
    const unsigned char* s = (const unsigned char*)luaL_checklstring(L, 1, &n);
    lua_Integer pos = luaL_checkinteger(L, 2), c = luaL_checkinteger(L, 3), i;
    lua_Integer size = luaL_checkinteger(L, 4);
    int big = lua_toboolean(L, 5);
    luaL_argcheck(L, size == 2 || size == 4, 4, "size 2 or 4 expected");
    luaL_argcheck(L, pos >= 0 && (size_t)pos <= n, 2, "position out of range");
    luaL_argcheck(L, c >= 0 && c <= INT_MAX && (size_t)c <= (n - (size_t)pos) / (size_t)size, 3,
                  "count out of range");
    luaL_checkstack(L, (int)c, "too many results");
    s += pos;
    for (i = 0; i < c; i++, s += size) {
        uint32_t v;
        if (size == 2) v = big ? ((uint32_t)s[0] << 8 | s[1]) : ((uint32_t)s[1] << 8 | s[0]);
        else if (big) v = (uint32_t)s[0] << 24 | (uint32_t)s[1] << 16 | (uint32_t)s[2] << 8 | s[3];
        else v = (uint32_t)s[3] << 24 | (uint32_t)s[2] << 16 | (uint32_t)s[1] << 8 | s[0];
        lua_pushinteger(L, (lua_Integer)v);
    }
    return (int)c;
}

/* unpackHex(s, pos, counts, withOff, base) -> values: the reader of
 * perl/pack.lua's unpack fast path for a template of 'H' codes alone, each
 * with an even count or '*' (counts: the list of the counts, -1 for '*';
 * the caller's guarantee). Per code the general loop's lines: a count of
 * bytes (count / 2, at most what is left from pos; '*' all that is left)
 * as lower-case hex digits, '' for none, pos moved by it (backwards when
 * pos was beyond the end); with withOff the end position plus base last. */
static int util_unpackHex(lua_State* L) {
    static const char hex[] = "0123456789abcdef";
    size_t n;
    const unsigned char* s = (const unsigned char*)luaL_checklstring(L, 1, &n);
    lua_Integer pos = luaL_checkinteger(L, 2), m, k;
    int withOff = lua_toboolean(L, 4);
    lua_Integer base = withOff ? luaL_checkinteger(L, 5) : 0;
    luaL_checktype(L, 3, LUA_TTABLE);
    luaL_argcheck(L, pos >= 0, 2, "position out of range");
    m = (lua_Integer)lua_rawlen(L, 3);
    luaL_argcheck(L, m <= INT_MAX - 1, 3, "too many codes");
    luaL_checkstack(L, (int)m + 2, "too many results");
    for (k = 1; k <= m; k++) {
        lua_Integer count, len, left = (lua_Integer)n - pos;
        lua_rawgeti(L, 3, k);
        count = lua_tointeger(L, -1);
        lua_pop(L, 1);
        len = count < 0 ? left : (count / 2 < left ? count / 2 : left);
        if (len > 0) {
            luaL_Buffer b;
            const unsigned char* p = s + pos;
            char* out = luaL_buffinitsize(L, &b, (size_t)len * 2);
            lua_Integer i;
            for (i = 0; i < len; i++) {
                out[2 * i] = hex[p[i] >> 4];
                out[2 * i + 1] = hex[p[i] & 15];
            }
            luaL_pushresultsize(&b, (size_t)len * 2);
        } else {
            lua_pushliteral(L, "");
        }
        pos += len;
    }
    if (withOff) lua_pushinteger(L, pos + base);
    return (int)m + withOff;
}

/* nikonDecrypt(data, ci, cj, ck) -> string: the byte loop of Nikon.pm's
 * Decrypt (the lines in the comment at the call in Nikon.lua): per byte
 * cj = (cj + ci * ck) & 0xff, ck = (ck + 1) & 0xff, and the byte xor cj --
 * the bytes of data (a string or a byte carray) decrypted, a string of the
 * same length. */
static int util_nikonDecrypt(lua_State* L) {
    size_t n, i;
    const unsigned char* s = util_bytes_arg(L, 1, &n);
    lua_Integer ci = luaL_checkinteger(L, 2), cj = luaL_checkinteger(L, 3), ck = luaL_checkinteger(L, 4);
    luaL_Buffer b;
    unsigned char* out = (unsigned char*)luaL_buffinitsize(L, &b, n);
    for (i = 0; i < n; i++) {
        cj = (lua_Integer)(((lua_Unsigned)cj + (lua_Unsigned)ci * (lua_Unsigned)ck) & 0xff);
        ck = (lua_Integer)(((lua_Unsigned)ck + 1) & 0xff);
        out[i] = (unsigned char)(s[i] ^ (unsigned char)cj);
    }
    luaL_pushresultsize(&b, n);
    return 1;
}

/*------------------------------------------------------------------------------
 * Write path helpers (see the header): the key list of a tag table and the
 * subdirectory scan of Writer.pl's GetAddDirHash, Get16u & Co. and Set16u /
 * Set32u as C closures, RandomAccess's read of a file handle, and the
 * pointer loop of Fixup::ApplyFixup.
 *----------------------------------------------------------------------------*/

/* keysCopy(h, list) -> a fresh copy of list when h has exactly the keys of
 * list (as many keys as list has elements, each element a key of h; raw
 * access, as next/rawget), else nil. */
static int util_keysCopy(lua_State* L) {
    lua_Integer m, n = 0, i;
    luaL_checktype(L, 1, LUA_TTABLE);
    luaL_checktype(L, 2, LUA_TTABLE);
    lua_settop(L, 2);
    m = (lua_Integer)lua_rawlen(L, 2);
    lua_pushnil(L);
    while (lua_next(L, 1)) {
        lua_pop(L, 1);
        if (++n > m) {
            lua_pushnil(L);
            return 1;
        }
    }
    if (n != m) {
        lua_pushnil(L);
        return 1;
    }
    lua_createtable(L, m < INT_MAX ? (int)m : 0, 0);
    for (i = 1; i <= m; i++) {
        lua_rawgeti(L, 2, i);
        lua_pushvalue(L, -1);
        if (lua_rawget(L, 1) == LUA_TNIL) {
            lua_pushnil(L);
            return 1;
        }
        lua_pop(L, 1);
        lua_rawseti(L, 3, i);
    }
    return 1;
}

/* sortedKeys(h) -> the keys of h (raw, as next) sorted the way perl.keys
 * sorts them when the host collates bytewise: by name -- a string is its
 * own name, an integer its decimal digits -- compared byte by byte (a
 * shorter name before a longer one it begins), and an integer before a
 * string of the same name (perl.keys's type order, 'number' < 'string').
 * nil when h has a key of another kind (a float, a boolean, a table ...),
 * which the Lua sort names through perl.str/refName. Fewer than two keys
 * come back in next's order, as from the Lua version. */
typedef struct {
    const char* name;   /* a string key's bytes, or buf */
    size_t len;
    int isInt;
    int idx;            /* the key's position in the scratch list */
    char buf[24];       /* an integer's digits */
} sk_entry;

/* qsort comparator over pointers to entries (the entries stay in place, so
 * an integer's name may point into its own entry) */
static int sk_compare(const void* a, const void* b) {
    const sk_entry* x = *(const sk_entry* const*)a;
    const sk_entry* y = *(const sk_entry* const*)b;
    size_t n = x->len < y->len ? x->len : y->len;
    int c = memcmp(x->name, y->name, n);
    if (c != 0) return c;
    if (x->len != y->len) return x->len < y->len ? -1 : 1;
    return y->isInt - x->isInt;
}

static int util_sortedKeys(lua_State* L) {
    lua_Integer n = 0, i;
    sk_entry* e;
    sk_entry** p;
    luaL_checktype(L, 1, LUA_TTABLE);
    lua_settop(L, 1);
    lua_pushnil(L);
    while (lua_next(L, 1)) {
        lua_pop(L, 1);
        n++;
    }
    if (n >= INT_MAX / 2 || (size_t)n > ((size_t)-1) / (sizeof(sk_entry) + sizeof(sk_entry*))) {
        lua_pushnil(L);
        return 1;
    }
    lua_createtable(L, (int)n, 0);                              /* 2: result */
    if (n < 2) {
        if (n == 1) {
            lua_pushnil(L);
            lua_next(L, 1);
            lua_pop(L, 1);
            lua_rawseti(L, 2, 1);
        }
        return 1;
    }
    lua_createtable(L, (int)n, 0);                              /* 3: keys */
    e = (sk_entry*)lua_newuserdatauv(L, (size_t)n * sizeof(sk_entry), 0);  /* 4 */
    p = (sk_entry**)lua_newuserdatauv(L, (size_t)n * sizeof(sk_entry*), 0); /* 5 */
    i = 0;
    lua_pushnil(L);
    while (lua_next(L, 1)) {
        sk_entry* k;
        lua_pop(L, 1);
        if (i >= n) {           /* (h is not changed here; for safety) */
            lua_pushnil(L);
            return 1;
        }
        k = &e[i];
        p[i] = k;
        k->idx = (int)(i + 1);
        if (lua_type(L, -1) == LUA_TSTRING) {
            k->name = lua_tolstring(L, -1, &k->len);
            k->isInt = 0;
        } else if (lua_isinteger(L, -1)) {
            int w = snprintf(k->buf, sizeof(k->buf), LUA_INTEGER_FMT, lua_tointeger(L, -1));
            k->name = k->buf;
            k->len = (size_t)w;
            k->isInt = 1;
        } else {
            lua_pushnil(L);
            return 1;
        }
        /* (the list keeps a long string key alive for name, too) */
        lua_pushvalue(L, -1);
        lua_rawseti(L, 3, i + 1);
        i++;
    }
    if (i != n) {
        lua_pushnil(L);
        return 1;
    }
    qsort(p, (size_t)n, sizeof(sk_entry*), sk_compare);
    for (i = 0; i < n; i++) {
        lua_rawgeti(L, 3, p[i]->idx);
        lua_rawseti(L, 2, i + 1);
    }
    lua_settop(L, 2);
    return 1;
}

/* dropKeys(list, skip) -> list, the elements k for which skip[k] is true
 * (Lua truth, an indexing with metamethods) removed in place, the order of
 * the others kept. */
static int util_dropKeys(lua_State* L) {
    lua_Integer n, i, j = 0;
    luaL_checktype(L, 1, LUA_TTABLE);
    luaL_checktype(L, 2, LUA_TTABLE);
    lua_settop(L, 2);
    n = (lua_Integer)lua_rawlen(L, 1);
    for (i = 1; i <= n; i++) {
        lua_rawgeti(L, 1, i);
        lua_pushvalue(L, -1);
        lua_gettable(L, 2);
        if (lua_toboolean(L, -1)) {
            lua_pop(L, 2);
            continue;
        }
        lua_pop(L, 1);
        if (++j != i) lua_rawseti(L, 1, j);
        else lua_pop(L, 1);
    }
    for (i = j + 1; i <= n; i++) {
        lua_pushnil(L);
        lua_rawseti(L, 1, i);
    }
    lua_settop(L, 1);
    return 1;
}

/* Perl truth of the value at idx, as truthy(v) (perl.truthy); the stack is
 * left as it was. Userdata other than a byte carray take util_truthy's own
 * path through a call. */
static int util_truthy_at(lua_State* L, int idx) {
    int r;
    idx = lua_absindex(L, idx);
    switch (lua_type(L, idx)) {
    case LUA_TNONE: case LUA_TNIL:
        return 0;
    case LUA_TBOOLEAN:
        return lua_toboolean(L, idx);
    case LUA_TNUMBER:
        if (lua_isinteger(L, idx)) return lua_tointeger(L, idx) != 0;
        return lua_tonumber(L, idx) != 0.0;
    case LUA_TSTRING: {
        size_t n;
        const char* s = lua_tolstring(L, idx, &n);
        return !(n == 0 || (n == 1 && s[0] == '0'));
    }
    case LUA_TUSERDATA:
        lua_pushcfunction(L, util_truthy);
        lua_pushvalue(L, idx);
        lua_call(L, 1, 1);
        r = lua_toboolean(L, -1);
        lua_pop(L, 1);
        return r;
    default:
        return 1;
    }
}

/* The loop body of GetAddDirHash for the tag info at index ti under the tag
 * ID at index key (the arguments of util_addDirScan at their indices). */
#define ADS_EDITDIRS 3
#define ADS_ADDDIRS 4
#define ADS_PARENT 5
#define ADS_ADDHASH 6
#define ADS_EDITHASH 7
static void util_ads_info(lua_State* L, int ti, int key) {
    int top = lua_gettop(L), sd, dn;
    lua_getfield(L, ti, "SubDirectory");
    if (!lua_toboolean(L, -1)) {
        lua_settop(L, top);
        return;
    }
    sd = lua_gettop(L);
    lua_getfield(L, sd, "DirName");
    if (!util_truthy_at(L, -1)) {
        /* use tag name for directory name and save for next time */
        lua_pop(L, 1);
        lua_getfield(L, ti, "Name");
        lua_pushvalue(L, -1);
        lua_setfield(L, sd, "DirName");
    }
    dn = lua_gettop(L);
    lua_pushvalue(L, dn);
    lua_gettable(L, ADS_EDITDIRS);
    if (util_truthy_at(L, -1) && lua_compare(L, -1, ADS_PARENT, LUA_OPEQ)) {
        lua_pushvalue(L, key);
        lua_pushvalue(L, ti);
        lua_settable(L, ADS_EDITHASH);
        lua_pushvalue(L, dn);
        lua_gettable(L, ADS_ADDDIRS);
        if (util_truthy_at(L, -1)) {
            lua_pushvalue(L, key);
            lua_pushvalue(L, ti);
            lua_settable(L, ADS_ADDHASH);
        }
    }
    lua_settop(L, top);
}

/* addDirScan(keys, tagTable, editDirs, addDirs, parent, addDirHash,
 * editDirHash, getTagInfoList): the loop of GetAddDirHash over the tag IDs
 * in keys, in their order: the tag info list of each as
 * GetTagInfoList(tagTable, tagID) returns it -- a tag info hash alone (the
 * table's value, a table without [1]), the table's value itself when it is
 * a list, and getTagInfoList (the Lua function) called for any other value
 * -- and for each tag info of the list in its order the loop body. */
static int util_addDirScan(lua_State* L) {
    lua_Integer n, i, j;
    luaL_checktype(L, 1, LUA_TTABLE);
    luaL_checktype(L, ADS_ADDHASH, LUA_TTABLE);
    luaL_checktype(L, ADS_EDITHASH, LUA_TTABLE);
    luaL_checktype(L, 8, LUA_TFUNCTION);
    lua_settop(L, 8);
    n = (lua_Integer)lua_rawlen(L, 1);
    for (i = 1; i <= n; i++) {
        int key, list;
        lua_rawgeti(L, 1, i);
        key = lua_gettop(L);
        lua_pushvalue(L, key);
        lua_gettable(L, 2);
        if (lua_type(L, -1) != LUA_TTABLE) {
            lua_pop(L, 1);
            lua_pushvalue(L, 8);
            lua_pushvalue(L, 2);
            lua_pushvalue(L, key);
            lua_call(L, 2, 1);
        } else if (lua_geti(L, -1, 1) == LUA_TNIL) {
            /* a tag info hash: the loop body for it alone */
            lua_pop(L, 1);
            util_ads_info(L, key + 1, key);
            lua_settop(L, key - 1);
            continue;
        } else {
            lua_pop(L, 1);
        }
        list = lua_gettop(L);
        for (j = 1; lua_geti(L, list, j) != LUA_TNIL; j++) {
            util_ads_info(L, list + 1, key);
            lua_pop(L, 1);
        }
        lua_settop(L, key - 1);
    }
    return 0;
}

/* The bytes of a carray of one-byte elements at idx (writable or only
 * readable), or NULL for anything else. */
static unsigned char* util_carray_bytes(lua_State* L, int idx, size_t* len, int writable) {
    const carray_capi* capi;
    carray_info info;
    if (lua_type(L, idx) != LUA_TUSERDATA) return NULL;
    capi = carray_get_capi(L, idx, NULL);
    if (!capi) return NULL;
    if (writable) {
        carray* a = capi->toWritableCarray(L, idx, &info);
        if (!a || info.elementSize != 1) return NULL;
        *len = info.elementCount;
        if (info.elementCount == 0) return (unsigned char*)"";
        return (unsigned char*)capi->getWritableElementPtr(a, 0, info.elementCount);
    } else {
        const carray* a = capi->toReadableCarray(L, idx, &info);
        if (!a || info.elementSize != 1) return NULL;
        *len = info.elementCount;
        if (info.elementCount == 0) return (unsigned char*)"";
        return (unsigned char*)capi->getReadableElementPtr(a, 0, info.elementCount);
    }
}

/* The unsigned integer of size (1, 2 or 4) bytes at p, big- or
 * little-endian. */
static uint32_t util_read_uint(const unsigned char* p, lua_Integer size, int big) {
    if (size == 1) return p[0];
    if (size == 2) return big ? ((uint32_t)p[0] << 8 | p[1]) : ((uint32_t)p[1] << 8 | p[0]);
    if (big) return (uint32_t)p[0] << 24 | (uint32_t)p[1] << 16 | (uint32_t)p[2] << 8 | p[3];
    return (uint32_t)p[3] << 24 | (uint32_t)p[2] << 16 | (uint32_t)p[1] << 8 | p[0];
}

/* v (fits size bytes) as size (2 or 4) bytes at p, big- or little-endian. */
static void util_write_uint(unsigned char* p, lua_Integer v, lua_Integer size, int big) {
    if (size == 2) {
        p[big ? 0 : 1] = (unsigned char)(v >> 8);
        p[big ? 1 : 0] = (unsigned char)v;
    } else {
        p[big ? 0 : 3] = (unsigned char)(v >> 24);
        p[big ? 1 : 2] = (unsigned char)(v >> 16);
        p[big ? 2 : 1] = (unsigned char)(v >> 8);
        p[big ? 3 : 0] = (unsigned char)v;
    }
}

/* Get8u & Co.: (dataPt, pos) with a string or a byte carray and an integer
 * pos with the value inside the data -> the value; any other call goes to
 * the Lua version (upvalue 1, the upstream line). Upvalue 2 is the byte
 * order table ([1] big-endian for the unsigned, [2] for the signed codes),
 * 3 the size, 4 true for a signed value. */
static int util_getint_fast(lua_State* L) {
    size_t n;
    const unsigned char* p;
    lua_Integer pos, size = lua_tointeger(L, lua_upvalueindex(3));
    int sgn = lua_toboolean(L, lua_upvalueindex(4)), big = 0;
    uint32_t v;
    if (lua_type(L, 1) == LUA_TSTRING) p = (const unsigned char*)lua_tolstring(L, 1, &n);
    else p = util_carray_bytes(L, 1, &n, 0);
    if (!p || !lua_isinteger(L, 2)) return util_fallback(L);
    pos = lua_tointeger(L, 2);
    if (pos < 0 || (size_t)pos > n || n - (size_t)pos < (size_t)size) return util_fallback(L);
    if (size > 1) {
        lua_rawgeti(L, lua_upvalueindex(2), sgn ? 2 : 1);
        big = lua_toboolean(L, -1);
        lua_pop(L, 1);
    }
    v = util_read_uint(p + pos, size, big);
    if (!sgn) lua_pushinteger(L, (lua_Integer)v);
    else if (size == 1) lua_pushinteger(L, (lua_Integer)(int8_t)v);
    else if (size == 2) lua_pushinteger(L, (lua_Integer)(int16_t)v);
    else lua_pushinteger(L, (lua_Integer)(int32_t)v);
    return 1;
}

/* Set16u / Set32u: (val[, dataPt, pos]) with an integer val that fits the
 * size, and no dataPt (nil or none) or a byte carray with an integer pos
 * and the value inside it -> the packed bytes (also written at pos); any
 * other call goes to the Lua version (upvalue 1). Upvalue 2 is the byte
 * order table (as for util_getint_fast), 3 the size. */
static int util_setint_fast(lua_State* L) {
    lua_Integer val, pos, size = lua_tointeger(L, lua_upvalueindex(3));
    unsigned char b[4];
    int big;
    if (!lua_isinteger(L, 1)) return util_fallback(L);
    val = lua_tointeger(L, 1);
    if (val < 0 || val > (size == 2 ? (lua_Integer)0xffff : (lua_Integer)0xffffffff)) {
        return util_fallback(L);
    }
    lua_rawgeti(L, lua_upvalueindex(2), 1);
    big = lua_toboolean(L, -1);
    lua_pop(L, 1);
    util_write_uint(b, val, size, big);
    if (!lua_isnoneornil(L, 2)) {
        size_t n;
        unsigned char* p = util_carray_bytes(L, 2, &n, 1);
        if (!p || !lua_isinteger(L, 3)) return util_fallback(L);
        pos = lua_tointeger(L, 3);
        if (pos < 0 || (size_t)pos > n || n - (size_t)pos < (size_t)size) return util_fallback(L);
        memcpy(p + pos, b, (size_t)size);
    }
    lua_pushlstring(L, (const char*)b, (size_t)size);
    return 1;
}

/* getIntFn(lua, order, size, signed) / setIntFn(lua, order, size): the C
 * closures above. */
static const int util_types_ftnb[] = { LUA_TFUNCTION, LUA_TTABLE, LUA_TNUMBER, LUA_TBOOLEAN };
static int util_getIntFn(lua_State* L) {
    lua_Integer size = luaL_checkinteger(L, 3);
    luaL_argcheck(L, size == 1 || size == 2 || size == 4, 3, "size 1, 2 or 4 expected");
    return util_make(L, util_getint_fast, 4, util_types_ftnb);
}
static int util_setIntFn(lua_State* L) {
    lua_Integer size = luaL_checkinteger(L, 3);
    luaL_argcheck(L, size == 2 || size == 4, 3, "size 2 or 4 expected");
    return util_make(L, util_setint_fast, 3, util_types_ftnb);
}

/* fread(fp, len) -> the data, nil at the end of the file or on a read
 * error, or false for a call the caller's Lua path takes (fp not an open
 * file handle of the io library, len not a positive integer). See the
 * header for the two reads. */
#define UTIL_FREAD_FIRST 8192
static int util_fread(lua_State* L) {
    luaL_Stream* fs = (luaL_Stream*)luaL_testudata(L, 1, LUA_FILEHANDLE);
    lua_Integer len;
    size_t want, nr, got;
    luaL_Buffer b;
    char* d;
    FILE* f;
    if (!fs || fs->closef == NULL || !lua_isinteger(L, 2) || (len = lua_tointeger(L, 2)) <= 0
        || (lua_Unsigned)len > (lua_Unsigned)(~(size_t)0 / 2)) {
        lua_pushboolean(L, 0);
        return 1;
    }
    f = fs->f;
    clearerr(f);
    luaL_buffinit(L, &b);
    want = (size_t)len > UTIL_FREAD_FIRST ? UTIL_FREAD_FIRST : (size_t)len;
    d = luaL_prepbuffsize(&b, want);
    got = nr = fread(d, 1, want, f);
    luaL_addsize(&b, nr);
    if (nr == want && got < (size_t)len) {
        want = (size_t)len - got;
        d = luaL_prepbuffsize(&b, want);
        nr = fread(d, 1, want, f);
        luaL_addsize(&b, nr);
        got += nr;
    }
    if (ferror(f) || got == 0) {
        lua_pushnil(L);
        return 1;
    }
    luaL_pushresult(&b);
    return 1;
}

/* freadline(fp, rs) -> the line: the bytes of an open file handle of the io
 * library up to and including the first occurrence of the separator rs (a
 * non-empty string), or up to the end of the file or a read error -- ''
 * when nothing is left -- with the file positioned right after them; false
 * for a call the caller's Lua path takes (fp not an open file handle, rs
 * not a non-empty string). Perl's `<$fp>` with `$/` = rs for
 * RandomAccess's direct ReadLine: the stream's own buffer is read, where the
 * Lua path reads a whole chunk and seeks back past the separator. */
static int util_freadline(lua_State* L) {
    luaL_Stream* fs = (luaL_Stream*)luaL_testudata(L, 1, LUA_FILEHANDLE);
    size_t rl;
    const char* rs = lua_type(L, 2) == LUA_TSTRING ? lua_tolstring(L, 2, &rl) : NULL;
    luaL_Buffer b;
    FILE* f;
    int c, last;
    if (!fs || fs->closef == NULL || !rs || rl == 0) {
        lua_pushboolean(L, 0);
        return 1;
    }
    f = fs->f;
    last = (unsigned char)rs[rl - 1];
    clearerr(f);
    luaL_buffinit(L, &b);
    while ((c = getc(f)) != EOF) {
        luaL_addchar(&b, (char)c);
        if (c == last && luaL_bufflen(&b) >= rl
            && memcmp(luaL_buffaddr(&b) + luaL_bufflen(&b) - rl, rs, rl) == 0) break;
    }
    luaL_pushresult(&b);
    return 1;
}

/* fixupShift(pointers, start, shift, dataPt, size, big) -> i: the pointer
 * loop of ApplyFixup from the first pointer on -- pointers[i] += start and,
 * when shift is not 0, the signed value of size (2 or 4) bytes there
 * (byte order big) plus shift written back unsigned -- up to the first
 * pointer it cannot take (a pointer or start/shift that is not an integer
 * within +-2^62, dataPt not a byte carray, a value outside the data, a sum
 * outside 0..2^(8*size)-1), whose index i it returns (#pointers + 1 when
 * done): the caller's loop goes on from there. */
static int util_fixupShift(lua_State* L) {
    lua_Integer n, i, start, shift, size;
    int big;
    size_t len = 0;
    unsigned char* p = NULL;
    luaL_checktype(L, 1, LUA_TTABLE);
    size = luaL_checkinteger(L, 5);
    luaL_argcheck(L, size == 2 || size == 4, 5, "size 2 or 4 expected");
    big = lua_toboolean(L, 6);
    n = (lua_Integer)lua_rawlen(L, 1);
    if (!util_small_int(L, 2, &start) || !util_small_int(L, 3, &shift)) {
        lua_pushinteger(L, 1);
        return 1;
    }
    if (shift != 0) {
        p = util_carray_bytes(L, 4, &len, 1);
        if (!p) {
            lua_pushinteger(L, 1);
            return 1;
        }
    }
    for (i = 1; i <= n; i++) {
        lua_Integer ptr, v;
        lua_rawgeti(L, 1, i);
        if (!util_small_int(L, -1, &ptr)) {
            lua_pop(L, 1);
            break;
        }
        lua_pop(L, 1);
        ptr += start;
        if (shift != 0) {
            uint32_t u;
            if (ptr < 0 || (size_t)ptr > len || len - (size_t)ptr < (size_t)size) break;
            u = util_read_uint(p + ptr, size, big);
            v = (size == 2 ? (lua_Integer)(int16_t)u : (lua_Integer)(int32_t)u) + shift;
            if (v < 0 || v > (size == 2 ? (lua_Integer)0xffff : (lua_Integer)0xffffffff)) break;
            util_write_uint(p + ptr, v, size, big);
        }
        lua_pushinteger(L, ptr);
        lua_rawseti(L, 1, i);
    }
    lua_pushinteger(L, i);
    return 1;
}

/*------------------------------------------------------------------------------
 * Read path helpers (see the header): XMP.pm's ParseXMPElement and
 * ExifTool.pm's GroupMatches. The regex matches of the Lua lines they run
 * are spelled out on the bytes; PCRE2 compiles those patterns without UTF
 * and with its default (C locale) tables, so \w is [A-Za-z0-9_], \s is
 * [\t\n\v\f\r ] and $ matches at the end or before a final "\n".
 *----------------------------------------------------------------------------*/

/* [-\w:.\x80-\xff], the name characters of the XMP element patterns */
static int xmp_namech(unsigned char c) {
    return c >= 0x80 || (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') ||
           (c >= '0' && c <= '9') || c == '_' || c == '-' || c == ':' || c == '.';
}

/* \s */
static int xmp_space(unsigned char c) {
    return c == ' ' || (c >= '\t' && c <= '\r');
}

/* The 0-based offset of the first '>' at or after from, or n if there is
 * none. The last answer is kept (gt[0] the offset searched from, gt[1] the
 * answer): it holds for every from between the two, and the searches of one
 * call mostly move forward, so a long run of '<' without a later '>' is not
 * scanned to the end again for each of them (the regex engine does that). */
static size_t xmp_gt(const unsigned char* d, size_t n, size_t from, size_t* gt) {
    const unsigned char* q;
    if (gt[0] <= from && from <= gt[1]) return gt[1];
    q = from < n ? (const unsigned char*)memchr(d + from, '>', n - from) : NULL;
    gt[0] = from;
    gt[1] = q ? (size_t)(q - d) : n;
    return gt[1];
}

/* The offset just past the first occurrence of the three bytes t at or
 * after from, or 0 if there is none (an end offset is never 0). */
static size_t xmp_find3(const unsigned char* d, size_t n, size_t from, const char* t) {
    while (from < n && n - from >= 3) {
        const unsigned char* q = (const unsigned char*)memchr(d + from, t[0], n - from - 2);
        if (!q) return 0;
        from = (size_t)(q - d);
        if (q[1] == (unsigned char)t[1] && q[2] == (unsigned char)t[2]) return from + 3;
        from++;
    }
    return 0;
}

/* The tl bytes t at offset at of the n bytes d? */
static int xmp_lit(const unsigned char* d, size_t n, size_t at, const char* t, size_t tl) {
    return at <= n && n - at >= tl && memcmp(d + at, t, tl) == 0;
}

/* xmpElement(data, pos, end) -> prop, attrs, valStart, valEnd, wasComment,
 * pos; nothing for the loop's `break`; false, message for an error (its
 * `goto lastElement`). The lines of ParseXMPElement's element loop from the
 * search for the next element to the end of the search for its closing
 * token (in the comment at the call in XMP.lua): data a string or a byte
 * carray, pos and end 0-based offsets, pos within the data and not beyond
 * end - 4 (the loop has checked that). An element skipped by the lines (a
 * "<?" or "</" token, CDATA, a comment) goes round again, after the loop's
 * own `pos > end - 4` check, as their `goto nextElement` does. */
static int util_xmpElement(lua_State* L) {
    size_t n, plen = 0, gt[2] = { 1, 0 };
    const unsigned char* d = util_bytes_arg(L, 1, &n);
    lua_Integer pos = luaL_checkinteger(L, 2);
    lua_Integer end = luaL_checkinteger(L, 3);
    const unsigned char* prop = NULL;
    size_t as = 0, ae = 0, al;
    int wasComment = 0, strip = 0;
    lua_Integer valStart, valEnd;
    luaL_argcheck(L, pos >= 0 && (size_t)pos <= n, 2, "offset within the data expected");
    for (;;) {
        /* $$dataPt =~ m/<([?\/]?)([-\w:.\x80-\xff]+|!--)([^>]*)>|(<!\[CDATA\[)/g:
         * at each '<' the first alternative takes an optional '?' or '/', the
         * longest run of name characters (or "!--") and the bytes up to the
         * next '>' -- it fails only without a later '>' (a shorter run cannot
         * help); the second needs "![CDATA[" right after the '<' */
        size_t s, k, r, q, mend = 0;
        int c1 = 0, cdata = 0;
        for (s = (size_t)pos;; s++) {
            const unsigned char* lt = s < n ? (const unsigned char*)memchr(d + s, '<', n - s) : NULL;
            if (!lt) break;
            s = (size_t)(lt - d);
            k = s + 1;
            c1 = 0;
            if (k < n && (d[k] == '?' || d[k] == '/')) { c1 = 1; k++; }
            if (k < n && xmp_namech(d[k])) {
                for (r = k; r < n && xmp_namech(d[r]); r++) {}
                q = xmp_gt(d, n, r, gt);
                if (q == n) continue;
                prop = d + k; plen = r - k; as = r; ae = q; mend = q + 1;
                break;
            }
            if (xmp_lit(d, n, k, "!--", 3)) {
                q = xmp_gt(d, n, k + 3, gt);
                if (q == n) continue;
                prop = d + k; plen = 3; as = k + 3; ae = q; mend = q + 1;
                break;
            }
            /* (after a '?' or '/' neither alternative can match: the byte
             *  is no name character, and not the '!' of "![CDATA[") */
            if (!c1 && xmp_lit(d, n, s + 1, "![CDATA[", 8)) {
                cdata = 1; mend = s + 9;
                break;
            }
        }
        if (!mend || (lua_Integer)mend > end) return 0;
        pos = (lua_Integer)mend;
        if (c1) goto nextElement;
        if (cdata) { /* skip CDATA */
            size_t p = xmp_find3(d, n, (size_t)pos, "]]>");
            if (p && (lua_Integer)p <= end) { pos = (lua_Integer)p; goto nextElement; }
            lua_pushboolean(L, 0);
            lua_pushliteral(L, "Missing CDATA terminator");
            return 2;
        }
        if (plen == 3 && memcmp(prop, "!--", 3) == 0) { /* skip comments */
            size_t p;
            al = ae - as;
            /* $attrs =~ /--$/ */
            if ((al >= 2 && d[ae - 1] == '-' && d[ae - 2] == '-') ||
                (al >= 3 && d[ae - 1] == '\n' && d[ae - 2] == '-' && d[ae - 3] == '-')) goto nextElement;
            p = xmp_find3(d, n, (size_t)pos, "-->");
            if (p) { pos = (lua_Integer)p; goto nextElement; }
            return 0;
        }
        break;
    nextElement:
        if (pos > end - 4) return 0;
    }
    valStart = pos;
    /* $attrs =~ s/\/$//: a '/' at the end or before a final "\n" */
    al = ae - as;
    if (al >= 1 && d[ae - 1] == '/') strip = 1;
    else if (al >= 2 && d[ae - 1] == '\n' && d[ae - 2] == '/') strip = 2;
    if (!strip) {
        int nesting = 1;
        for (;;) {
            /* $$dataPt =~ m/<(?:(\/?)$prop([-\w:.\x80-\xff]*)(.*?(\/?))>|(!\[CDATA\[|!--))/sg:
             * at each '<', with and then without a '/', the name, the
             * longest run of name characters after it and the bytes up to
             * the next '>' (again failing only without one; $4 is the '/'
             * just before that '>', if it belongs to $3); else "![CDATA["
             * or "!--" */
            size_t s, r, r2, q, mend = 0, d3len = 0;
            int d1 = 0, d2t = 0, d4 = 0, d5 = 0;
            for (s = (size_t)pos;; s++) {
                const unsigned char* lt = s < n ? (const unsigned char*)memchr(d + s, '<', n - s) : NULL;
                int sl;
                if (!lt) break;
                s = (size_t)(lt - d);
                for (sl = 1; sl >= 0; sl--) {
                    size_t k = s + 1;
                    if (sl) {
                        if (k < n && d[k] == '/') k++;
                        else continue;
                    }
                    if (!xmp_lit(d, n, k, (const char*)prop, plen)) continue;
                    r = k + plen;
                    for (r2 = r; r2 < n && xmp_namech(d[r2]); r2++) {}
                    q = xmp_gt(d, n, r2, gt);
                    if (q == n) continue;
                    d1 = sl;
                    d2t = r2 > r && !(r2 - r == 1 && d[r] == '0');  /* Perl truth of $2 */
                    d3len = q - r2;
                    d4 = q > r2 && d[q - 1] == '/';
                    mend = q + 1;
                    break;
                }
                if (mend) break;
                if (xmp_lit(d, n, s + 1, "![CDATA[", 8)) { d5 = 1; mend = s + 9; break; }
                if (xmp_lit(d, n, s + 1, "!--", 3)) { d5 = 2; mend = s + 4; break; }
            }
            if (!mend || (lua_Integer)mend > end) {
                lua_pushboolean(L, 0);
                lua_pushliteral(L, "XMP format error (no closing tag for ");
                lua_pushlstring(L, (const char*)prop, plen);
                lua_pushliteral(L, ")");
                lua_concat(L, 3);
                return 2;
            }
            pos = (lua_Integer)mend;
            if (d5) { /* find end of CDATA or comment section */
                size_t p = xmp_find3(d, n, (size_t)pos, d5 == 1 ? "]]>" : "-->");
                if (p && (lua_Integer)p <= end) {
                    pos = (lua_Integer)p;
                    if (d5 == 2) wasComment = 1;
                    continue;
                }
                lua_pushboolean(L, 0);
                if (d5 == 1) lua_pushliteral(L, "Missing CDATA terminator");
                else lua_pushliteral(L, "Missing comment terminator");
                return 2;
            }
            if (d2t) continue;  /* ignore opening properties with different names */
            if (d1) {
                nesting--;
                if (nesting != 0) continue;
                valEnd = pos - (lua_Integer)plen - (lua_Integer)d3len - 3;
                break;          /* this element is complete */
            }
            if (!d4) nesting++; /* a nested opening token (or empty element) */
        }
    } else {
        valEnd = valStart;
    }
    lua_pushlstring(L, (const char*)prop, plen);
    if (strip == 2) {
        luaL_Buffer b;
        luaL_buffinit(L, &b);
        luaL_addlstring(&b, (const char*)d + as, al - 2);
        luaL_addchar(&b, '\n');
        luaL_pushresult(&b);
    } else {
        lua_pushlstring(L, (const char*)d + as, al - (size_t)strip);
    }
    lua_pushinteger(L, valStart);
    lua_pushinteger(L, valEnd);
    if (wasComment) lua_pushinteger(L, 1);
    else lua_pushnil(L);
    lua_pushinteger(L, pos);
    return 6;
}

/* xmpAttr(attrs, pos) -> attr, val, pos, or nothing for the loop's `break`:
 * one attribute of ParseXMPElement's attribute loop (the lines in the
 * comment at the call in XMP.lua), pos the 0-based pos($attrs). */
static int util_xmpAttr(lua_State* L) {
    size_t n, s, k = 0, j = 0, q;
    const unsigned char* a = (const unsigned char*)luaL_checklstring(L, 1, &n);
    lua_Integer pos = luaL_checkinteger(L, 2);
    unsigned char quote = 0;
    luaL_argcheck(L, pos >= 0, 2, "non-negative offset expected");
    /* $attrs =~ /(\S+?)\s*=\s*(['"])/g: the first start of a run of
     * non-space bytes with an end k inside the run (the shortest first)
     * after which \s*=\s*['"] follows. A later start in the same run has
     * only a subset of these ends, so the search goes on after the run. */
    for (s = (size_t)pos; s < n && !quote;) {
        size_t run;
        if (xmp_space(a[s])) { s++; continue; }
        for (run = s; run < n && !xmp_space(a[run]); run++) {}
        for (k = s + 1; k <= run; k++) {
            for (j = k; j < n && xmp_space(a[j]); j++) {}
            if (j >= n || a[j] != '=') continue;
            for (j++; j < n && xmp_space(a[j]); j++) {}
            if (j < n && (a[j] == '\'' || a[j] == '"')) { quote = a[j]; break; }
        }
        if (!quote) s = run;
    }
    if (!quote) return 0;
    /* $attrs =~ /$quote/g from just after the quote */
    for (q = j + 1; q < n && a[q] != quote; q++) {}
    if (q >= n) return 0;
    lua_pushlstring(L, (const char*)a + s, k - s);
    lua_pushlstring(L, (const char*)a + j + 1, q - j - 1);
    lua_pushinteger(L, (lua_Integer)q + 1);
    return 3;
}

/* groupFind(groups, grp, lc) -> found: GroupMatches's loop over the group
 * names of a tag for a group name without regex characters (the lines in
 * the comment at the call in lexiftool.lua): groups[0 .. #groups] read as
 * Lua reads them, a string compared with grp with its letters A-Z lowered
 * (lc of a string, ASCII only), any other value given to lc and compared
 * with ==. */
static int util_groupFind(lua_State* L) {
    lua_Integer i, n;
    size_t gl;
    const char* g;
    luaL_checktype(L, 1, LUA_TTABLE);
    g = luaL_checklstring(L, 2, &gl);
    n = luaL_len(L, 1);
    for (i = 0; i <= n; i++) {
        int t = lua_geti(L, 1, i);
        if (t == LUA_TSTRING) {
            size_t sl, j;
            const char* s = lua_tolstring(L, -1, &sl);
            if (sl == gl) {
                for (j = 0; j < sl; j++) {
                    unsigned char c = (unsigned char)s[j];
                    if (c >= 'A' && c <= 'Z') c = (unsigned char)(c + ('a' - 'A'));
                    if (c != (unsigned char)g[j]) break;
                }
                if (j == sl) {
                    lua_pushboolean(L, 1);
                    return 1;
                }
            }
        } else if (t != LUA_TNIL) {
            int eq;
            lua_pushvalue(L, 3);
            lua_insert(L, -2);
            lua_call(L, 1, 1);
            eq = lua_compare(L, -1, 2, LUA_OPEQ);
            if (eq) {
                lua_pushboolean(L, 1);
                return 1;
            }
        }
        lua_pop(L, 1);
    }
    lua_pushboolean(L, 0);
    return 1;
}

/* pdfUnpredict(stream, cols) -> data, or nil and the byte: the anti-predictor
 * loop of DecodeStream ('up' prediction, the lines in the comment at the call
 * in PDF.lua). The stream (a string or a byte carray) is a series of rows:
 * a filter byte, which must be 2, and the row's bytes, each added modulo 256
 * to the byte in the same column of the row before (zeros above the first
 * row); the predictor row is appended after each. cols is a number compared
 * as the Lua lines compare it: the loop runs while more than cols bytes are
 * left (Lua's mixed integer/float comparison, a NaN never), a row has as
 * many bytes as `for k = 1, cols` counts (none for cols < 1), and the bytes
 * left after the last row are dropped. A filter byte other than 2 -- or none,
 * when cols < 0 leaves the loop running at the end of the data -- ends it:
 * nil and the byte (nil past the end), for the caller's warning. */
static int util_pdfUnpredict(lua_State* L) {
    size_t len, ncols, rem, k, done = 0;
    const unsigned char* s = util_bytes_arg(L, 1, &len);
    unsigned char* out;
    luaL_Buffer b;
    int isInt = lua_isinteger(L, 2);
    lua_Integer ci = 0;
    lua_Number cf = 0;
    if (isInt) ci = lua_tointeger(L, 2);
    else cf = luaL_checknumber(L, 2);
#define UTIL_MORE(r) (isInt ? (ci < 0 || (lua_Unsigned)(r) > (lua_Unsigned)ci) : ((lua_Number)(r) > cf))
    if (!UTIL_MORE(len)) {
        lua_pushliteral(L, "");
        return 1;
    }
    /* more than cols bytes, so a cols of 1 or more is below len */
    if (isInt) ncols = ci > 0 ? (size_t)ci : 0;
    else ncols = cf >= 1 ? (size_t)cf : 0;
    /* at most len / (ncols + 1) rows of ncols bytes; each row is the one
     * before it (zeros for the first) plus the row's bytes */
    luaL_buffinit(L, &b);
    out = (unsigned char*)luaL_prepbuffsize(&b, (len / (ncols + 1)) * ncols);
    rem = len;
    while (UTIL_MORE(rem)) {
        if (rem == 0 || *s != 2) {
            lua_pushnil(L);
            if (rem == 0) lua_pushnil(L);
            else lua_pushinteger(L, *s);
            return 2;
        }
        s++;
        if (done == 0) {
            memcpy(out, s, ncols);
        } else {
            for (k = 0; k < ncols; k++) out[done + k] = (unsigned char)(out[done + k - ncols] + s[k]);
        }
        s += ncols;
        rem -= ncols + 1;
        done += ncols;
    }
#undef UTIL_MORE
    luaL_addsize(&b, done);
    luaL_pushresult(&b);
    return 1;
}

/* The closing delimiter of the opening delimiter at s[j] (ReadToNested's
 * %closingDelim), if it is one. */
static int pdf_closing(const unsigned char* s, size_t n, size_t j, const char** cl) {
    switch (s[j]) {
    case '(': *cl = ")"; return 1;
    case '[': *cl = "]"; return 1;
    case '<': *cl = (j + 1 < n && s[j + 1] == '<') ? ">>" : ">"; return 1;
    default: return 0;
    }
}
/* pdfNested(data, pos, delim) -> end, or nil, or false and pos: the scan of
 * ReadToNested (PDF.lua, the lines in the comment there) from the 0-based
 * pos of data (a string or a byte carray) with the closing delimiters in
 * the list delim (most deeply nested first, the bottom ''), which is
 * updated as the Lua lines update it (inserted and removed at 1). Each
 * match of /(\\*)(\(|\)|<{1,2}|>{1,2}|\[|\]|%)/ is the first of these
 * delimiter bytes at or after pos, with the backslashes right before it
 * (not before pos) and a second '<' or '>' taken along. Returns the end of
 * the outermost closing delimiter, nil where no delimiter is left (the
 * caller reads more data), or false and the position after a '%' outside
 * a literal string (the caller removes the comment). */
static int util_pdfNested(lua_State* L) {
    size_t n, pos, j, i, len2;
    const unsigned char* s = util_bytes_arg(L, 1, &n);
    lua_Integer p = luaL_checkinteger(L, 2);
    lua_Integer depth, k;
    char top[3];            /* delim[1]: '', ')', ']', '>' or '>>' */
    luaL_checktype(L, 3, LUA_TTABLE);
    if (p < 0) return luaL_argerror(L, 2, "negative position");
    pos = (size_t)p;
    depth = (lua_Integer)lua_rawlen(L, 3);
#define PDF_TOP() do { size_t tl = 0; const char* t = NULL; top[0] = 0; \
        if (lua_rawgeti(L, 3, 1) == LUA_TSTRING) t = lua_tolstring(L, -1, &tl); \
        if (t && tl <= 2) { memcpy(top, t, tl); top[tl] = 0; } else if (t) { top[0] = '?'; top[1] = 0; } \
        lua_pop(L, 1); } while (0)
    PDF_TOP();
    for (;;) {
        const char* cl;
        size_t bs;
        /* the next delimiter byte */
        for (j = pos; j < n; j++) {
            unsigned char c = s[j];
            if (c == '(' || c == ')' || c == '<' || c == '>' || c == '[' || c == ']' || c == '%') break;
        }
        if (j >= n) {
            lua_pushnil(L);
            return 1;
        }
        for (i = j; i > pos && s[i - 1] == '\\'; i--) {}
        bs = j - i;
        len2 = ((s[j] == '<' || s[j] == '>') && j + 1 < n && s[j + 1] == s[j]) ? 2 : 1;
        pos = j + len2;
        /* are we in a literal string? */
        if (top[0] == ')' && top[1] == 0) {
            /* ignore escaped delimiters (preceded by odd number of \'s) */
            if (bs & 1) continue;
            /* ignore all delimiters but unescaped braces */
            if (!(s[j] == '(' || s[j] == ')')) continue;
        } else if (s[j] == '%') {
            lua_pushboolean(L, 0);
            lua_pushinteger(L, (lua_Integer)pos);
            return 2;
        }
        if (pdf_closing(s, n, j, &cl)) {
            /* push the corresponding closing delimiter */
            for (k = depth; k >= 1; k--) {
                lua_rawgeti(L, 3, k);
                lua_rawseti(L, 3, k + 1);
            }
            lua_pushstring(L, cl);
            lua_rawseti(L, 3, 1);
            depth++;
            strcpy(top, cl);
            continue;
        }
        /* c2 is ')', ']', '>' or '>>' */
        if (!(strlen(top) == len2 && top[0] == (char)s[j] && (len2 == 1 || top[1] == (char)s[j]))) {
            /* handle the case where we find a ">>>" and interpret it
             * as ">> >" instead of "> >>" */
            if (!(len2 == 2 && s[j] == '>' && top[0] == '>' && top[1] == 0)) continue;
            pos--;
        }
        /* remove from nesting list */
        for (k = 1; k < depth; k++) {
            lua_rawgeti(L, 3, k + 1);
            lua_rawseti(L, 3, k);
        }
        if (depth >= 1) {
            lua_pushnil(L);
            lua_rawseti(L, 3, depth);
            depth--;
        }
        PDF_TOP();
        /* keep going if we have more nested delimiters */
        if (top[0]) continue;
        lua_pushinteger(L, (lua_Integer)pos);
        return 1;
    }
#undef PDF_TOP
}

/* PCRE2's \s and \d without UTF or UCP (its default "C" tables). */
#define PDF_SPACE(c) ((c) == ' ' || ((c) >= '\t' && (c) <= '\r'))
#define PDF_DIGIT(c) ((c) >= '0' && (c) <= '9')

/* pdfArray(data, pos, list) -> val, en, or nil: the element loop of
 * ExtractObject's array branch (PDF.lua, the lines in the comment there)
 * from the 0-based pos of the string data. Each match of
 * /\s*(\S[^[(\/<>\s]*)/ -- the white space skipped, the first other byte
 * and the run after it of bytes that are neither white space nor one of
 * "[(/<>" -- is a value: a number followed by /\G\s+(\d+)\s+R/ is made
 * the reference {ref = 'SCALAR', value = 'N G R'} (the match taken along),
 * and each value is appended to list. Returns at a value that starts with
 * '<', '[' or '(' (nested: the caller reads it, with the end of the match),
 * or nil where no value is left. */
static int util_pdfArray(lua_State* L) {
    size_t n, pos, j, e;
    const unsigned char* s = (const unsigned char*)luaL_checklstring(L, 1, &n);
    lua_Integer p = luaL_checkinteger(L, 2);
    lua_Integer len;
    luaL_checktype(L, 3, LUA_TTABLE);
    if (p < 0) return luaL_argerror(L, 2, "negative position");
    pos = (size_t)p;
    len = (lua_Integer)luaL_len(L, 3);
    for (;;) {
        unsigned char c;
        for (j = pos; j < n && PDF_SPACE(s[j]); j++) {}
        if (j >= n) {
            lua_pushnil(L);
            return 1;
        }
        for (e = j + 1; e < n; e++) {
            c = s[e];
            if (PDF_SPACE(c) || c == '[' || c == '(' || c == '/' || c == '<' || c == '>') break;
        }
        pos = e;
        c = s[j];
        if (c == '<' || c == '[' || c == '(') {
            lua_pushlstring(L, (const char*)s + j, e - j);
            lua_pushinteger(L, (lua_Integer)pos);
            return 2;
        }
        if (PDF_DIGIT(c)) {
            /* \G\s+(\d+)\s+R */
            size_t k = pos, d0, d1;
            while (k < n && PDF_SPACE(s[k])) k++;
            if (k > pos && k < n && PDF_DIGIT(s[k])) {
                d0 = k;
                while (k < n && PDF_DIGIT(s[k])) k++;
                d1 = k;
                while (k < n && PDF_SPACE(s[k])) k++;
                if (k > d1 && k < n && s[k] == 'R') {
                    luaL_Buffer b;
                    lua_createtable(L, 0, 2);
                    lua_pushliteral(L, "SCALAR");
                    lua_setfield(L, -2, "ref");
                    luaL_buffinit(L, &b);
                    luaL_addlstring(&b, (const char*)s + j, e - j);
                    luaL_addchar(&b, ' ');
                    luaL_addlstring(&b, (const char*)s + d0, d1 - d0);
                    luaL_addstring(&b, " R");
                    luaL_pushresult(&b);
                    lua_setfield(L, -2, "value");
                    lua_rawseti(L, 3, ++len);
                    pos = k + 1;
                    continue;
                }
            }
        }
        lua_pushlstring(L, (const char*)s + j, e - j);
        lua_rawseti(L, 3, ++len);
    }
}

/* A byte of a PDF name in ExtractObject's dictionary pattern:
 * [^/[\]()<>{}\s]. */
#define PDF_NAME(c) (!PDF_SPACE(c) && (c) != '/' && (c) != '[' && (c) != ']' && (c) != '(' \
                     && (c) != ')' && (c) != '<' && (c) != '>' && (c) != '{' && (c) != '}')

/* pdfDict(data, pos, dict, tags) -> tag, val, en, or nil: the entry loop of
 * ExtractObject's dictionary part (PDF.lua, the lines in the comment there)
 * from the 0-based pos of the string data. Each match of
 * /(\s*)\/([^\/[\]()<>{}\s]+)\s*(\S[^[(\/<>\s]*)/ is the first '/' at or
 * after pos with a name and a value after it: the longest name, white
 * space, and the value as in pdfArray; where only white space follows the
 * name, the regex gives the name's last byte to the value (a name of two
 * bytes or more), else it moves on to the next '/'. An entry whose value is
 * not nested (no '<', '[' or '(' first; a number followed by
 * /\G\s+(\d+)\s+R/ made the reference {ref = 'SCALAR', value = 'N G R'})
 * and whose tag is not yet in dict with a Perl-true value is saved
 * (tags[#tags + 1] = tag; dict[tag] = val) here. Returns the match of an
 * entry it leaves to the caller -- a nested value, or a duplicate tag --
 * or nil where no entry is left. */
static int util_pdfDict(lua_State* L) {
    size_t n, pos, i, t0, t1, v0, v1;
    const unsigned char* s = (const unsigned char*)luaL_checklstring(L, 1, &n);
    lua_Integer p = luaL_checkinteger(L, 2);
    lua_Integer ntags;
    luaL_checktype(L, 3, LUA_TTABLE);
    luaL_checktype(L, 4, LUA_TTABLE);
    if (p < 0) return luaL_argerror(L, 2, "negative position");
    pos = (size_t)p;
    ntags = (lua_Integer)luaL_len(L, 4);
    for (;;) {
        unsigned char c;
        int dup;
        /* the first '/' with a match */
        for (i = pos; ; i++) {
            size_t k;
            while (i < n && s[i] != '/') i++;
            if (i >= n) {
                lua_pushnil(L);
                return 1;
            }
            for (k = i + 1; k < n && PDF_NAME(s[k]); k++) {}
            if (k == i + 1) continue;           /* no name */
            t0 = i + 1;
            t1 = k;
            while (k < n && PDF_SPACE(s[k])) k++;
            if (k < n) {
                v0 = k;
            } else if (t1 - t0 >= 2) {
                v0 = --t1;                      /* the name's last byte */
            } else {
                continue;
            }
            break;
        }
        for (v1 = v0 + 1; v1 < n; v1++) {
            c = s[v1];
            if (PDF_SPACE(c) || c == '[' || c == '(' || c == '/' || c == '<' || c == '>') break;
        }
        pos = v1;
        c = s[v0];
        lua_pushlstring(L, (const char*)s + t0, t1 - t0);        /* tag */
        lua_pushvalue(L, -1);
        lua_rawget(L, 3);
        dup = util_truthy_at(L, -1);
        lua_pop(L, 1);
        if (dup || c == '<' || c == '[' || c == '(') {
            lua_pushlstring(L, (const char*)s + v0, v1 - v0);    /* val */
            lua_pushinteger(L, (lua_Integer)pos);
            return 3;
        }
        if (PDF_DIGIT(c)) {
            /* \G\s+(\d+)\s+R */
            size_t k = pos, d0, d1;
            while (k < n && PDF_SPACE(s[k])) k++;
            if (k > pos && k < n && PDF_DIGIT(s[k])) {
                d0 = k;
                while (k < n && PDF_DIGIT(s[k])) k++;
                d1 = k;
                while (k < n && PDF_SPACE(s[k])) k++;
                if (k > d1 && k < n && s[k] == 'R') {
                    luaL_Buffer b;
                    lua_createtable(L, 0, 2);
                    lua_pushliteral(L, "SCALAR");
                    lua_setfield(L, -2, "ref");
                    luaL_buffinit(L, &b);
                    luaL_addlstring(&b, (const char*)s + v0, v1 - v0);
                    luaL_addchar(&b, ' ');
                    luaL_addlstring(&b, (const char*)s + d0, d1 - d0);
                    luaL_addstring(&b, " R");
                    luaL_pushresult(&b);
                    lua_setfield(L, -2, "value");
                    pos = k + 1;
                    goto save;
                }
            }
        }
        lua_pushlstring(L, (const char*)s + v0, v1 - v0);
    save:
        /* stack: tag, val */
        lua_pushvalue(L, -2);
        lua_rawseti(L, 4, ++ntags);
        lua_rawset(L, 3);
    }
}

/* tagKeyGrep(tagHash, tag, list) -> true, or false: SetFoundTags's loop
 * over the keys of tagHash for a tag of [-_A-Za-z0-9] only (the lines in
 * the comment at the call in lexiftool.lua): each key, in the order of
 * next(), that matches /^TAG( \(|$)/i -- the tag's bytes first, ASCII
 * letters in either case, then " (", the end, or a newline at the end --
 * is appended to list. false, with list as it was, where a key is not a
 * string (the Lua lines take that). */
static int util_tagKeyGrep(lua_State* L) {
    size_t tl, i;
    const char* t;
    lua_Integer n, n0;
    luaL_checktype(L, 1, LUA_TTABLE);
    t = luaL_checklstring(L, 2, &tl);
    luaL_checktype(L, 3, LUA_TTABLE);
    n0 = n = (lua_Integer)luaL_len(L, 3);
    lua_pushnil(L);
    while (lua_next(L, 1)) {
        size_t kl;
        const char* k;
        lua_pop(L, 1);
        if (lua_type(L, -1) != LUA_TSTRING) {
            lua_pop(L, 1);
            while (n > n0) {
                lua_pushnil(L);
                lua_rawseti(L, 3, n--);
            }
            lua_pushboolean(L, 0);
            return 1;
        }
        k = lua_tolstring(L, -1, &kl);
        if (kl < tl) continue;
        for (i = 0; i < tl; i++) {
            unsigned char a = (unsigned char)k[i], b = (unsigned char)t[i];
            if (a >= 'A' && a <= 'Z') a = (unsigned char)(a + ('a' - 'A'));
            if (b >= 'A' && b <= 'Z') b = (unsigned char)(b + ('a' - 'A'));
            if (a != b) break;
        }
        if (i < tl) continue;
        if (kl == tl || (kl == tl + 1 && k[tl] == '\n') || (k[tl] == ' ' && kl > tl + 1 && k[tl + 1] == '(')) {
            lua_pushvalue(L, -1);
            lua_rawseti(L, 3, ++n);
        }
    }
    lua_pushboolean(L, 1);
    return 1;
}

static const luaL_Reg util_funcs[] = {
    { "base64decode", util_base64decode },
    { "pbRecord", util_pbRecord },
    { "pbIsProtobuf", util_pbIsProtobuf },
    { "pbWalk", util_pbWalk },
    { "hdrpDecrypt", util_hdrpDecrypt },
    { "gmtime64", util_gmtime64 },
    { "truthy", util_truthy },
    { "packU", util_packU },
    { "unpackInts", util_unpackInts },
    { "unpackHex", util_unpackHex },
    { "nikonDecrypt", util_nikonDecrypt },
    { "substr", util_substr },
    { "length", util_length },
    { "join", util_join },
    { "str", util_str },
    { "lc", util_lc },
    { "ref", util_ref },
    { "int", util_int },
    { "grep", util_grep },
    { "matches", util_matches },
    { "isMatch", util_isMatch },
    { "subst", util_subst },
    { "keysCopy", util_keysCopy },
    { "sortedKeys", util_sortedKeys },
    { "dropKeys", util_dropKeys },
    { "addDirScan", util_addDirScan },
    { "getIntFn", util_getIntFn },
    { "setIntFn", util_setIntFn },
    { "fread", util_fread },
    { "freadline", util_freadline },
    { "fixupShift", util_fixupShift },
    { "xmpElement", util_xmpElement },
    { "xmpAttr", util_xmpAttr },
    { "groupFind", util_groupFind },
    { "tagKeyGrep", util_tagKeyGrep },
    { "pdfUnpredict", util_pdfUnpredict },
    { "pdfNested", util_pdfNested },
    { "pdfArray", util_pdfArray },
    { "pdfDict", util_pdfDict },
    { NULL, NULL }
};

#if defined(LEXIFTOOL_ROCK_VERSION)
#  define UTIL_STRINGIFY(x) #x
#  define UTIL_TOSTRING(x) UTIL_STRINGIFY(x)
#endif

int luaopen_lexiftool_util(lua_State* L) {
    luaL_newlib(L, util_funcs);
#if defined(LEXIFTOOL_ROCK_VERSION)
    lua_pushliteral(L, UTIL_TOSTRING(LEXIFTOOL_ROCK_VERSION));
    lua_setfield(L, -2, "rockVersion");
#endif
    return 1;
}
