// -----------------------------------------------------------------------------
// Portions derived from libopus 1.5.2 (BSD-3-Clause).
// Copyright 2001-2023 Xiph.Org, Skype Limited, Octasic, Jean-Marc Valin,
// Timothy B. Terriberry, CSIRO, Gregory Maxwell, Mark Borgerding,
// Erik de Castro Lopo, Mozilla, Amazon.
// See LICENSES/BSD-3-Clause-libopus.txt and THIRD_PARTY_NOTICES.md.
// -----------------------------------------------------------------------------
// Generated from libopus 1.5.2 celt/rate.c.
// Do not edit by hand.

OPUS_LOG2_FRAC_TABLE: array[0..23] of Byte = (
  0, 8, 13, 16, 19, 21, 23, 24, 26, 27, 28, 29,
  30, 31, 32, 32, 33, 34, 34, 35, 36, 36, 37, 37
);

OPUS_MAXN_TABLE: array[0..14] of SmallInt = (
  32767, 32767, 32767, 1476, 283, 109, 60, 40,
  29, 24, 20, 18, 16, 14, 13
);

OPUS_MAXK_TABLE: array[0..14] of SmallInt = (
  32767, 32767, 32767, 32767, 1172, 238, 95, 53,
  36, 27, 22, 18, 16, 15, 13
);

