#!/usr/bin/perl
#------------------------------------------------------------------------------
# File:         tools/pod_render.pl
#
# Description:  Renders lexiftool's POD (tools/usage_rules.lua) with Perl's
#               own POD renderers, for tools/gen_usage.lua and
#               src/test/test_usage.lua.
#
# Usage:        perl tools/pod_render.pl text FILE.pod
#               perl tools/pod_render.pl man FILE.pod NAME SECTION
#
#               text: Pod::Text with its defaults -- what upstream's -h
#                     prints through perldoc when the output is not a
#                     terminal (the same as `pod2text`).
#               man:  Pod::Man. The date field stays blank, so the page does
#                     not change with the day it is generated; the fixed-width
#                     font is CR, which groff has on every device (Pod::Man's
#                     default CW draws a warning per use on a terminal).
#------------------------------------------------------------------------------

use strict;
use warnings;

my ($kind, $file, $name, $section) = @ARGV;
die "usage: $0 text|man FILE [NAME SECTION]\n" unless $kind and defined $file;

# LF line ends on every platform, so the generated files are the same
binmode STDOUT;

my $parser;
if ($kind eq 'text') {
    require Pod::Text;
    $parser = Pod::Text->new();
} elsif ($kind eq 'man') {
    die "$0: man needs NAME and SECTION\n" unless defined $name and defined $section;
    require Pod::Man;
    $parser = Pod::Man->new(
        center  => 'User Commands',
        date    => ' ',
        fixed   => 'CR',
        name    => $name,
        release => 'lexiftool',
        section => $section,
    );
} else {
    die "$0: unknown kind '$kind' (text or man)\n";
}
$parser->output_fh(*STDOUT);
$parser->parse_file($file);
