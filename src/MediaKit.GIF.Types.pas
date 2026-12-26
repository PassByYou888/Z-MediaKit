{ GIF87a / GIF89a shared types and byte helpers for the Z-GIF codec.

  Pure Pascal implementation (FPC 3.2.2 and Delphi compatible) with no external
  libraries and no C/FFmpeg dependency. The GIF codec family is:

    MediaKit.GIF.Types    - palette, frame and info records; byte helpers
    MediaKit.GIF.LZW      - GIF LZW encoder and decoder (LSB-first codes)
    MediaKit.GIF.Decoder  - GIF87a/89a parser, LZW frame decoder, animator
    MediaKit.GIF.Encoder  - palette quantizer and GIF89a animation writer
    GIF          - convenience facade built on the raster library

  Pixels cross the public API as Z.MemoryRaster.TMRaster (32-bit TRColor,
  low byte red, alpha in the high byte), so the codec works directly with
  the Z raster stack and never needs an intermediate bitmap format. }
unit MediaKit.GIF.Types;

{$DEFINE FPC_DELPHI_MODE}
{$I ..\dep\Z.Define.inc}
{$POINTERMATH ON}

interface

uses
  SysUtils, Classes, Z.Core;

const
  GIFMaxColors = 256;
  GIFMaxCodeCount = 4096;
  GIFNoTransparent = -1;

type
  { Raised for malformed GIF streams, unsupported LZW parameters and invalid
    encoder input (nil raster, canvas size mismatch, bad palette size). }
  EGIFError = class(Core_Exception);

  TGIFVersion = (gvGIF87a, gvGIF89a);

  { One palette entry. GIF palettes carry 8-bit RGB only; transparency is a
    separate index flag stored in the Graphic Control Extension. }
  TGIFColor = packed record
    R, G, B: Byte;
  end;
  PGIFColor = ^TGIFColor;
  TGIFColorArray = array of TGIFColor;

  { Graphic Control Extension disposal methods. gdmUnspecified behaves like
    gdmKeep. gdmRestoreBackground clears the frame rectangle to the canvas
    background; gdmRestorePrevious restores the canvas as it was before the
    frame was drawn. }
  TGIFDisposalMethod = (gdmUnspecified, gdmKeep, gdmRestoreBackground,
    gdmRestorePrevious);

  { Per-frame metadata taken from the image descriptor and the preceding
    Graphic Control Extension. TransparentIndex is 0..255 when
    HasTransparency is True and GIFNoTransparent (-1) otherwise. }
  TGIFFrameInfo = record
    Left, Top: Integer;
    Width, Height: Integer;
    Interlaced: Boolean;
    UsesLocalPalette: Boolean;
    PaletteSize: Integer;            // effective palette entries (local or global)
    DelayCs: Integer;                // 1/100 s delay field from the GCE
    Disposal: TGIFDisposalMethod;
    UserInput: Boolean;
    HasTransparency: Boolean;
    TransparentIndex: Integer;
    CompressedSize: Int64;           // LZW payload bytes (sub-blocks unwrapped)
    PixelCount: Int64;               // Width * Height
  end;

  { Whole-file metadata. LoopCount is meaningful only when HasLoopExtension
    is True: 0 loops forever, N > 0 repeats N extra times (NETSCAPE2.0 /
    ANIMEXTS1.0). TotalDelayCs sums all frame delays. }
  TGIFInfo = record
    Version: TGIFVersion;
    Width, Height: Integer;          // logical screen size (canvas)
    HasGlobalPalette: Boolean;
    GlobalPaletteSize: Integer;
    BackgroundIndex: Integer;
    AspectRatio: Byte;
    FrameCount: Integer;
    HasLoopExtension: Boolean;
    LoopCount: Integer;
    TotalDelayCs: Int64;
    Comment: string;                 // 0xFE comment extension (Latin-1 mapped)
    Application: string;             // 0xFF application identifier, e.g. NETSCAPE2.0
  end;

procedure InitGIFFrameInfo(out AInfo: TGIFFrameInfo);

{ Read / write a little-endian 16-bit value. GIF stores every multi-byte
  header field (dimensions, position, delay) in little-endian order. }
function GIFReadU16LE(const AData: TBytes; AOffset: Integer): Integer;
procedure GIFWriteU16LE(var AData: TBytes; AOffset: Integer; AValue: Integer);

{ 0x00RRGGBB packed color, handy for logs and diagnostics. }
function GIFColorRGB(const C: TGIFColor): LongWord;

{ Perceptual squared distance (weights 2:4:3) used by the quantizer and by
  nearest-color lookups. }
function GIFColorDistance(R1, G1, B1, R2, G2, B2: Integer): Integer;

{ Read ACount palette entries (3 bytes each) starting at AOffset. }
procedure GIFReadPalette(const AData: TBytes; AOffset, ACount: Integer;
  out APalette: TGIFColorArray);

{ Number of palette entries encoded in a packed field low 3 bits: 1 shl (n + 1). }
function GIFPaletteSizeFromPacked(APacked: Byte): Integer;
function GIFPackedFromPaletteSize(ATableSize: Integer): Byte;

function GIFVersionName(AVersion: TGIFVersion): string;
function GIFDisposalName(AMethod: TGIFDisposalMethod): string;

implementation

procedure InitGIFFrameInfo(out AInfo: TGIFFrameInfo);
begin
  FillChar(AInfo, SizeOf(AInfo), 0);
  AInfo.TransparentIndex := GIFNoTransparent;
  AInfo.PaletteSize := 0;
  AInfo.Disposal := gdmUnspecified;
end;

function GIFReadU16LE(const AData: TBytes; AOffset: Integer): Integer;
begin
  if (AOffset < 0) or (AOffset + 1 >= Length(AData)) then
    raise EGIFError.CreateFmt('GIF: read past end of data at offset %d', [AOffset]);
  Result := Integer(AData[AOffset]) or (Integer(AData[AOffset + 1]) shl 8);
end;

procedure GIFWriteU16LE(var AData: TBytes; AOffset: Integer; AValue: Integer);
begin
  if (AOffset < 0) or (AOffset + 1 >= Length(AData)) then
    raise EGIFError.CreateFmt('GIF: write past end of buffer at offset %d', [AOffset]);
  AData[AOffset] := Byte(AValue and $FF);
  AData[AOffset + 1] := Byte((AValue shr 8) and $FF);
end;

function GIFColorRGB(const C: TGIFColor): LongWord;
begin
  Result := (LongWord(C.R) shl 16) or (LongWord(C.G) shl 8) or LongWord(C.B);
end;

function GIFColorDistance(R1, G1, B1, R2, G2, B2: Integer): Integer;
var
  DR, DG, DB: Integer;
begin
  DR := R1 - R2;
  DG := G1 - G2;
  DB := B1 - B2;
  Result := 2 * DR * DR + 4 * DG * DG + 3 * DB * DB;
end;

procedure GIFReadPalette(const AData: TBytes; AOffset, ACount: Integer;
  out APalette: TGIFColorArray);
var
  i: Integer;
  P: Integer;
begin
  if (ACount < 0) or (ACount > GIFMaxColors) then
    raise EGIFError.CreateFmt('GIF: invalid palette size %d', [ACount]);
  if (AOffset < 0) or (AOffset + ACount * 3 > Length(AData)) then
    raise EGIFError.CreateFmt('GIF: palette at offset %d exceeds data', [AOffset]);
  SetLength(APalette, ACount);
  P := AOffset;
  i := 0;
  while i < ACount do
    begin
      APalette[i].R := AData[P];
      APalette[i].G := AData[P + 1];
      APalette[i].B := AData[P + 2];
      Inc(P, 3);
      Inc(i);
    end;
end;

function GIFPaletteSizeFromPacked(APacked: Byte): Integer;
begin
  Result := 1 shl ((APacked and $07) + 1);
end;

function GIFPackedFromPaletteSize(ATableSize: Integer): Byte;
var
  n, s: Integer;
begin
  if ATableSize < 2 then
    ATableSize := 2;
  n := 0;
  s := 2;
  while (s < ATableSize) and (n < 7) do
    begin
      Inc(s, s);
      Inc(n);
    end;
  Result := Byte(n);
end;

function GIFVersionName(AVersion: TGIFVersion): string;
begin
  if AVersion = gvGIF87a then
    Result := 'GIF87a'
  else
    Result := 'GIF89a';
end;

function GIFDisposalName(AMethod: TGIFDisposalMethod): string;
begin
  case AMethod of
    gdmKeep: Result := 'keep';
    gdmRestoreBackground: Result := 'restore-background';
    gdmRestorePrevious: Result := 'restore-previous';
  else
    Result := 'unspecified';
  end;
end;

end.