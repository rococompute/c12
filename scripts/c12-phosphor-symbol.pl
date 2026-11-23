#!/usr/bin/perl
# c12: wrap one Phosphor SVG (256x256 viewBox, a single filled <path>) in an
# SF Symbols custom-symbol template (Regular-M only), so the icon sizes with
# the font and sits on the text baseline like an SF Symbol. Driven by
# scripts/c12-phosphor-symbols.sh. Usage:
#   c12-phosphor-symbol.pl <in.svg> <out.svg> [box]
use strict; use warnings;
my ($in, $out, $box) = @ARGV;
$box //= 125;                       # 256-unit Phosphor grid -> template units (100pt reference)
open my $fh, '<', $in or die "$in: $!"; local $/; my $svg = <$fh>; close $fh;
$svg =~ /viewBox="0 0 256 256"/ or die "$in: unexpected viewBox";
my @paths = $svg =~ /<path d="([^"]+)"/g;
@paths == 1 or die "$in: expected one path";
my $d = $paths[0];
my ($baseM, $capM) = (1126, 1055.54);
my $mid = ($baseM + $capM) / 2;
my $s = $box / 256;
my $x0 = 1500;
my $y0 = $mid - $box / 2;
# Advance: Phosphor draws inside 24..232 of its 256 grid; trim the rest.
my ($ml, $mr) = ($x0 + 24 * $s, $x0 + 232 * $s);
my $x1 = $x0 + $box;
my $guide = 'style="fill:none;stroke:#27AAE1;opacity:1;stroke-width:0.5;"';
my $margin = 'style="fill:none;stroke:#00AEEF;stroke-width:0.5;opacity:1.0;"';
open my $o, '>', $out or die "$out: $!";
printf $o <<"SVG", $ml, $ml, $mr, $mr, $s, $s, $x0, $y0, $d;
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE svg PUBLIC "-//W3C//DTD SVG 1.1//EN" "http://www.w3.org/Graphics/SVG/1.1/DTD/svg11.dtd">
<svg version="1.1" xmlns="http://www.w3.org/2000/svg" xmlns:xlink="http://www.w3.org/1999/xlink" width="3300" height="2200">
 <!--glyph: "", point size: 100.0, font version: "", template writer version: "c12-phosphor 1"-->
 <g id="Notes">
  <rect height="2200" id="artboard" style="fill:white;opacity:1" width="3300" x="0" y="0"/>
  <text id="template-version" style="stroke:none;fill:black;font-family:sans-serif;font-size:13;" transform="matrix(1 0 0 1 3036 1933)">Template v.2.0</text>
 </g>
 <g id="Guides">
  <line id="Baseline-S" $guide x1="263" x2="3036" y1="696" y2="696"/>
  <line id="Capline-S" $guide x1="263" x2="3036" y1="625.541" y2="625.541"/>
  <line id="Baseline-M" $guide x1="263" x2="3036" y1="1126" y2="1126"/>
  <line id="Capline-M" $guide x1="263" x2="3036" y1="1055.54" y2="1055.54"/>
  <line id="Baseline-L" $guide x1="263" x2="3036" y1="1556" y2="1556"/>
  <line id="Capline-L" $guide x1="263" x2="3036" y1="1485.54" y2="1485.54"/>
  <line id="left-margin-Regular-M" $margin x1="%.3f" x2="%.3f" y1="1030.79" y2="1150.12"/>
  <line id="right-margin-Regular-M" $margin x1="%.3f" x2="%.3f" y1="1030.79" y2="1150.12"/>
 </g>
 <g id="Symbols">
  <g id="Regular-M" transform="matrix(%.6f 0 0 %.6f %.3f %.3f)">
   <path d="%s"/>
  </g>
 </g>
</svg>
SVG
close $o;
