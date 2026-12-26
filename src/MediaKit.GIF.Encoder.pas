{ GIF89a encoder with palette quantization and animation frame optimization.

  Pure Pascal implementation (FPC 3.2.2 and Delphi compatible) built on the
  Z raster library: input frames are Z.MemoryRaster.TMRaster instances (32-bit
  TRColor), output is a standard GIF89a byte stream with GCT/LCT, Graphic
  Control Extensions, NETSCAPE2.0 looping and optional comments.

  Palette pipeline (per frame):
    1. exact path   - collect distinct RGB colors; if they fit in the color
                      budget the palette is lossless and every pixel maps
                      exactly (no quantization error).
    2. median cut   - otherwise a 5:5:5 RGB histogram is split by weighted
                      median cut into MaxColors boxes, refined by two Lloyd
                      k-means iterations, and mapped through a 32768-entry
                      nearest-color LUT (optional Floyd-Steinberg dithering).

  Animation pipeline:
    - every frame is a full raster with the canvas size of the first frame;
    - with OptimizeFrames = True (default) consecutive frames are compared
      pixel-exactly with the previous frame, only the changed bounding box is
      written and unchanged pixels inside the box become the transparent
      index, so static screen regions cost almost nothing;
    - alpha below AlphaThreshold maps to the transparent index;
    - disposal method 1 (keep) is always used, so frames accumulate.

  Usage:

    Enc := TGIFEncoder.Create;
    try
      Enc.Options.MaxColors := 256;
    opt := enc.Options;
    opt.Dither := ADither;
      Enc.AddFrame(Raster1, 8);   // 8/100 s
      Enc.AddFrame(Raster2, 8);
      Enc.SaveToFile('out.gif');
    finally
      DisposeObject(Enc);
    end; }
unit MediaKit.GIF.Encoder;

{$DEFINE FPC_DELPHI_MODE}
{$I ..\dep\Z.Define.inc}
{$POINTERMATH ON}

interface

uses
  SysUtils, Classes, Z.Core, Z.MemoryRaster, Z.Agg.Color32,
  MediaKit.GIF.Types, MediaKit.GIF.LZW;

const
  GIFHistBits = 5;
  GIFHistBins = 1 shl (GIFHistBits * 3); // 32768
  GIFDefaultDelayCs = 10;

type
  { Encoder options. Set them before AddFrame (Reset keeps options). }
  TGIFEncoderOptions = record
    MaxColors: Integer;        // colour budget per frame, 2..256, default 256
    Dither: Boolean;           // Floyd-Steinberg error diffusion, default False
    OptimizeFrames: Boolean;   // delta-crop + transparent unchanged pixels
    Interlaced: Boolean;       // write interlaced image data
    LoopCount: Integer;        // 0 = loop forever; < 0 = omit NETSCAPE2.0
    AlphaThreshold: Byte;      // alpha < threshold becomes transparent (128)
    Comment: string;           // optional GIF comment extension
  end;

  { Streaming GIF89a writer. Frames are encoded when AddFrame is called;
    EncodeToBytes / SaveToStream / SaveToFile assemble the file. }
  TGIFEncoder = class(TCore_Object_Intermediate)
  private
    FOptions: TGIFEncoderOptions;
    FCanvasWidth, FCanvasHeight: Integer;
    FFrameCount: Integer;
    FFramesBuf: TBytes;
    FFramesLen: Integer;
    FPrevPixels: array of TRColor;
    FHasPrev: Boolean;
    FGlobalColors: TGIFColorArray;   // global color table (padded)
    FGlobalColorCount: Integer;      // used colors in the GCT
    FGlobalTableSize: Integer;       // entries in the GCT (power of two)
    FHasGlobal: Boolean;
    procedure SetDefaults;
    procedure AppendFrameByte(B: Byte);
    procedure AppendFrameBytes(const AData: TBytes; AOffset, ACount: Integer);
    procedure AppendFrameU16(AValue: Integer);
    procedure AppendFrameSubBlocks(const AData: TBytes);
    procedure AppendFramePalette(const APalette: TGIFColorArray; ATableSize: Integer);
  public
    constructor Create;
    destructor Destroy; override;

    { Discard all frames and the global palette; options are preserved. }
    procedure Reset;

    { Add one full-canvas frame. ADelayCs is the GIF delay in 1/100 s
      (clamped to 0..65535). The first frame fixes the canvas size. }
    procedure AddFrame(ARaster: TMRaster; ADelayCs: Integer = GIFDefaultDelayCs);

    function EncodeToBytes: TBytes;
    procedure SaveToStream(AStream: TStream);
    procedure SaveToFile(const AFileName: string);

    property Options: TGIFEncoderOptions read FOptions write FOptions;
    property FrameCount: Integer read FFrameCount;
    property CanvasWidth: Integer read FCanvasWidth;
    property CanvasHeight: Integer read FCanvasHeight;
  end;

{ One-shot helpers for single images. }
function EncodeRasterToGIFBytes(ARaster: TMRaster;
  ADelayCs: Integer = GIFDefaultDelayCs; ADither: Boolean = False): TBytes;
procedure SaveRasterAsGIFFile(const AFileName: string; ARaster: TMRaster;
  ADelayCs: Integer = GIFDefaultDelayCs; ADither: Boolean = False);

{ One-shot helper for an animation: every raster becomes one frame. }
function SaveRastersAsGIFFile(const AFileName: string;
  const ARasters: array of TMRaster; ADelayCs: Integer = GIFDefaultDelayCs;
  ALoopCount: Integer = 0; ADither: Boolean = False): Int64;

implementation

type
  TGIFIntArray = array of Integer;
  TGIFInt64Array = array of Int64;

  TGIFCutBox = record
    Lo, Hi: Integer;
    RMin, RMax, GMin, GMax, BMin, BMax: Integer;
    Weight: Int64;
  end;

{ TRColor is TRColorEntry = TBGRAColorEntry: memory bytes are B, G, R, A
  (low byte = blue). Do not use TAggRgba8 here - its byte order is RGBA. }
procedure SplitColor(const C: TRColor; out R, G, B, A: Byte);
begin
  B := Byte(C and $FF);
  G := Byte((C shr 8) and $FF);
  R := Byte((C shr 16) and $FF);
  A := Byte((C shr 24) and $FF);
end;

function ColorBin(R, G, B: Integer): Integer;
begin
  Result := ((R shr 3) shl 10) or ((G shr 3) shl 5) or (B shr 3);
end;

function ColorBinOf(const C: TRColor): Integer;
var
  R, G, B, A: Byte;
begin
  SplitColor(C, R, G, B, A);
  Result := ColorBin(R, G, B);
end;

{ ---------------------------------------------------------------- sorting }

function BinChannelKey(ABin, AChannel: Integer; const ACountArr: TGIFIntArray;
  const ASumR, ASumG, ASumB: TGIFInt64Array): Int64;
var
  cnt: Int64;
begin
  cnt := ACountArr[ABin];
  if cnt <= 0 then
    cnt := 1;
  case AChannel of
    0: Result := (ASumR[ABin] shl 8) div cnt;
    1: Result := (ASumG[ABin] shl 8) div cnt;
  else
    Result := (ASumB[ABin] shl 8) div cnt;
  end;
end;

procedure SortBinsByChannel(var ABins: TGIFIntArray; ALo, AHi, AChannel: Integer;
  const ACountArr: TGIFIntArray; const ASumR, ASumG, ASumB: TGIFInt64Array);
var
  i, j: Integer;
  pivotKey, k: Int64;
  tmp: Integer;

  procedure Swap(ax, ay: Integer);
  var
    t: Integer;
  begin
    t := ABins[ax];
    ABins[ax] := ABins[ay];
    ABins[ay] := t;
  end;

begin
  if ALo >= AHi then
    Exit;
  { median-of-three pivot to avoid worst-case behaviour on sorted data }
  i := (ALo + AHi) shr 1;
  if BinChannelKey(ABins[i], AChannel, ACountArr, ASumR, ASumG, ASumB) <
    BinChannelKey(ABins[ALo], AChannel, ACountArr, ASumR, ASumG, ASumB) then
    Swap(i, ALo);
  if BinChannelKey(ABins[AHi], AChannel, ACountArr, ASumR, ASumG, ASumB) <
    BinChannelKey(ABins[ALo], AChannel, ACountArr, ASumR, ASumG, ASumB) then
    Swap(AHi, ALo);
  if BinChannelKey(ABins[AHi], AChannel, ACountArr, ASumR, ASumG, ASumB) <
    BinChannelKey(ABins[i], AChannel, ACountArr, ASumR, ASumG, ASumB) then
    Swap(AHi, i);
  pivotKey := BinChannelKey(ABins[i], AChannel, ACountArr, ASumR, ASumG, ASumB);
  i := ALo;
  j := AHi;
  while i <= j do
    begin
      while BinChannelKey(ABins[i], AChannel, ACountArr, ASumR, ASumG, ASumB) < pivotKey do
        Inc(i);
      while BinChannelKey(ABins[j], AChannel, ACountArr, ASumR, ASumG, ASumB) > pivotKey do
        Dec(j);
      if i <= j then
        begin
          Swap(i, j);
          Inc(i);
          Dec(j);
        end;
    end;
  if ALo < j then
    SortBinsByChannel(ABins, ALo, j, AChannel, ACountArr, ASumR, ASumG, ASumB);
  if i < AHi then
    SortBinsByChannel(ABins, i, AHi, AChannel, ACountArr, ASumR, ASumG, ASumB);
end;

procedure ComputeBoxStats(var ABox: TGIFCutBox; const ABins: TGIFIntArray;
  const ACountArr: TGIFIntArray; const ASumR, ASumG, ASumB: TGIFInt64Array);
var
  k, bin, cnt, rv, gv, bv: Integer;
begin
  ABox.Weight := 0;
  ABox.RMin := 255;
  ABox.RMax := 0;
  ABox.GMin := 255;
  ABox.GMax := 0;
  ABox.BMin := 255;
  ABox.BMax := 0;
  for k := ABox.Lo to ABox.Hi do
    begin
      bin := ABins[k];
      cnt := ACountArr[bin];
      if cnt <= 0 then
        cnt := 1;
      rv := Integer((ASumR[bin] + cnt div 2) div cnt);
      gv := Integer((ASumG[bin] + cnt div 2) div cnt);
      bv := Integer((ASumB[bin] + cnt div 2) div cnt);
      if rv < ABox.RMin then ABox.RMin := rv;
      if rv > ABox.RMax then ABox.RMax := rv;
      if gv < ABox.GMin then ABox.GMin := gv;
      if gv > ABox.GMax then ABox.GMax := gv;
      if bv < ABox.BMin then ABox.BMin := bv;
      if bv > ABox.BMax then ABox.BMax := bv;
      ABox.Weight := ABox.Weight + ACountArr[bin];
    end;
end;

{ Build a palette of at most AMaxColors entries from the opaque pixels of
  APixels (AMask[i] <> 0 selects a pixel). AExact is True when the palette
  holds every distinct source color and pixel mapping can be lossless. }
procedure BuildPalette(const APixels: array of TRColor; AMask: TBytes;
  ACount, AMaxColors: Integer; out APalette: TGIFColorArray;
  out APaletteCount: Integer; out AExact: Boolean);
const
  ExactCap = 1024;
var
  exactKeys: array [0 .. ExactCap - 1] of LongWord;
  exactUsed: array [0 .. ExactCap - 1] of Byte;
  exactVals: array [0 .. ExactCap - 1] of Integer;
  i, bin, binCount, k, idx, exactCount, cnt: Integer;
  c: TRColor;
  r, g, b, a: Byte;
  overflow: Boolean;
  histCount: TGIFIntArray;
  histR, histG, histB: TGIFInt64Array;
  bins: TGIFIntArray;
  boxes: array of TGIFCutBox;
  boxCount, best, iter, channel, range, maxRange: Integer;
  bestScore: Int64;
  half, acc, s, oldHi: Int64;
  tr, tg, tb, tc: Int64;
  clusterCount: TGIFInt64Array;
  clusterR, clusterG, clusterB: TGIFInt64Array;
  bestIdx, bestDist, d, pr, pg, pb, pIdx: Integer;

  function ExactSlot(AKey: LongWord): LongWord;
  begin
    Result := LongWord((UInt64(AKey) * 40503) shr 7) and LongWord(ExactCap - 1);
  end;

  function ExactFind(AKey: LongWord): Integer;
  var
    hh: LongWord;
  begin
    hh := ExactSlot(AKey);
    while exactUsed[hh] <> 0 do
      begin
        if exactKeys[hh] = AKey then
          begin
            Result := exactVals[hh];
            Exit;
          end;
        hh := (hh + 1) and LongWord(ExactCap - 1);
      end;
    Result := -1;
  end;

  procedure ExactInsert(AKey: LongWord; AValue: Integer);
  var
    hh: LongWord;
  begin
    hh := ExactSlot(AKey);
    while exactUsed[hh] <> 0 do
      hh := (hh + 1) and LongWord(ExactCap - 1);
    exactUsed[hh] := 1;
    exactKeys[hh] := AKey;
    exactVals[hh] := AValue;
  end;

begin
  AExact := False;
  APaletteCount := 0;
  APalette := nil;
  if (ACount <= 0) or (AMaxColors <= 0) then
    Exit;
  if AMaxColors > GIFMaxColors then
    AMaxColors := GIFMaxColors;

  { ---- Pass 1: lossless exact palette when distinct colors fit the budget. ---- }
  FillChar(exactUsed[0], SizeOf(exactUsed), 0);
  exactCount := 0;
  overflow := False;
  for i := 0 to ACount - 1 do
    begin
      if (i < Length(AMask)) and (AMask[i] <> 0) then
        begin
          c := APixels[i];
          if ExactFind(c) < 0 then
            begin
              if exactCount >= AMaxColors then
                begin
                  overflow := True;
                  Break;
                end;
              ExactInsert(c, exactCount);
              Inc(exactCount);
            end;
        end;
    end;

  if not overflow then
    begin
      SetLength(APalette, exactCount);
      for i := 0 to ExactCap - 1 do
        if exactUsed[i] <> 0 then
          begin
            c := exactKeys[i];
            SplitColor(c, r, g, b, a);
            APalette[exactVals[i]].R := Byte(r);
            APalette[exactVals[i]].G := Byte(g);
            APalette[exactVals[i]].B := Byte(b);
          end;
      APaletteCount := exactCount;
      AExact := True;
      Exit;
    end;

  { ---- Pass 2: 5:5:5 RGB histogram of opaque pixels. ---- }
  SetLength(histCount, GIFHistBins);
  SetLength(histR, GIFHistBins);
  SetLength(histG, GIFHistBins);
  SetLength(histB, GIFHistBins);
  FillChar(histCount[0], GIFHistBins * SizeOf(Integer), 0);
  FillChar(histR[0], GIFHistBins * SizeOf(Int64), 0);
  FillChar(histG[0], GIFHistBins * SizeOf(Int64), 0);
  FillChar(histB[0], GIFHistBins * SizeOf(Int64), 0);

  for i := 0 to ACount - 1 do
    begin
      if (i < Length(AMask)) and (AMask[i] <> 0) then
        begin
          SplitColor(APixels[i], r, g, b, a);
          bin := ColorBin(r, g, b);
          Inc(histCount[bin]);
          Inc(histR[bin], r);
          Inc(histG[bin], g);
          Inc(histB[bin], b);
        end;
    end;

  SetLength(bins, 0);
  binCount := 0;
  for bin := 0 to GIFHistBins - 1 do
    if histCount[bin] > 0 then
      begin
        SetLength(bins, binCount + 1);
        bins[binCount] := bin;
        Inc(binCount);
      end;

  if binCount = 0 then
    begin
      AExact := True; // every pixel is transparent
      Exit;
    end;

  if binCount <= AMaxColors then
    begin
      SetLength(APalette, binCount);
      for idx := 0 to binCount - 1 do
        begin
          bin := bins[idx];
          cnt := histCount[bin];
          if cnt <= 0 then
            cnt := 1;
          APalette[idx].R := Byte((histR[bin] + cnt div 2) div cnt);
          APalette[idx].G := Byte((histG[bin] + cnt div 2) div cnt);
          APalette[idx].B := Byte((histB[bin] + cnt div 2) div cnt);
        end;
      APaletteCount := binCount;
      Exit;
    end;

  { ---- Pass 3: weighted median cut. ---- }
  SetLength(boxes, AMaxColors);
  boxCount := 1;
  boxes[0].Lo := 0;
  boxes[0].Hi := binCount - 1;
  ComputeBoxStats(boxes[0], bins, histCount, histR, histG, histB);

  while boxCount < AMaxColors do
    begin
      best := -1;
      bestScore := -1;
      for i := 0 to boxCount - 1 do
        begin
          if boxes[i].Lo < boxes[i].Hi then
            begin
              maxRange := boxes[i].RMax - boxes[i].RMin;
              if boxes[i].GMax - boxes[i].GMin > maxRange then
                maxRange := boxes[i].GMax - boxes[i].GMin;
              if boxes[i].BMax - boxes[i].BMin > maxRange then
                maxRange := boxes[i].BMax - boxes[i].BMin;
              if maxRange > 0 then
                begin
                  if boxes[i].Weight * maxRange > bestScore then
                    begin
                      bestScore := boxes[i].Weight * maxRange;
                      best := i;
                    end;
                end;
            end;
        end;
      if best < 0 then
        Break;

      range := boxes[best].RMax - boxes[best].RMin;
      channel := 0;
      if boxes[best].GMax - boxes[best].GMin > range then
        begin
          range := boxes[best].GMax - boxes[best].GMin;
          channel := 1;
        end;
      if boxes[best].BMax - boxes[best].BMin > range then
        channel := 2;

      SortBinsByChannel(bins, boxes[best].Lo, boxes[best].Hi, channel,
        histCount, histR, histG, histB);

      half := boxes[best].Weight div 2;
      acc := 0;
      s := boxes[best].Lo;
      while s < boxes[best].Hi do
        begin
          Inc(acc, histCount[bins[s]]);
          if acc >= half then
            Break;
          Inc(s);
        end;
      if s >= boxes[best].Hi then
        s := boxes[best].Hi - 1;
      oldHi := boxes[best].Hi;
      boxes[best].Hi := Integer(s);
      ComputeBoxStats(boxes[best], bins, histCount, histR, histG, histB);
      boxes[boxCount].Lo := Integer(s) + 1;
      boxes[boxCount].Hi := Integer(oldHi);
      ComputeBoxStats(boxes[boxCount], bins, histCount, histR, histG, histB);
      Inc(boxCount);
    end;

  SetLength(APalette, boxCount);
  for i := 0 to boxCount - 1 do
    begin
      tc := 0;
      tr := 0;
      tg := 0;
      tb := 0;
      for k := boxes[i].Lo to boxes[i].Hi do
        begin
          bin := bins[k];
          Inc(tc, histCount[bin]);
          Inc(tr, histR[bin]);
          Inc(tg, histG[bin]);
          Inc(tb, histB[bin]);
        end;
      if tc <= 0 then
        tc := 1;
      APalette[i].R := Byte((tr + tc div 2) div tc);
      APalette[i].G := Byte((tg + tc div 2) div tc);
      APalette[i].B := Byte((tb + tc div 2) div tc);
    end;
  APaletteCount := boxCount;

  { ---- Pass 4: two Lloyd k-means refinement iterations. ---- }
  for iter := 1 to 2 do
    begin
      SetLength(clusterCount, boxCount);
      SetLength(clusterR, boxCount);
      SetLength(clusterG, boxCount);
      SetLength(clusterB, boxCount);
      FillChar(clusterCount[0], boxCount * SizeOf(Int64), 0);
      FillChar(clusterR[0], boxCount * SizeOf(Int64), 0);
      FillChar(clusterG[0], boxCount * SizeOf(Int64), 0);
      FillChar(clusterB[0], boxCount * SizeOf(Int64), 0);

      for i := 0 to binCount - 1 do
        begin
          bin := bins[i];
          cnt := histCount[bin];
          if cnt <= 0 then
            cnt := 1;
          pr := Integer((histR[bin] + cnt div 2) div cnt);
          pg := Integer((histG[bin] + cnt div 2) div cnt);
          pb := Integer((histB[bin] + cnt div 2) div cnt);
          bestIdx := 0;
          bestDist := MaxInt;
          for pIdx := 0 to boxCount - 1 do
            begin
              d := GIFColorDistance(pr, pg, pb, APalette[pIdx].R,
                APalette[pIdx].G, APalette[pIdx].B);
              if d < bestDist then
                begin
                  bestDist := d;
                  bestIdx := pIdx;
                end;
            end;
          Inc(clusterCount[bestIdx], histCount[bin]);
          Inc(clusterR[bestIdx], histR[bin]);
          Inc(clusterG[bestIdx], histG[bin]);
          Inc(clusterB[bestIdx], histB[bin]);
        end;

      for i := 0 to boxCount - 1 do
        if clusterCount[i] > 0 then
          begin
            APalette[i].R := Byte((clusterR[i] + clusterCount[i] div 2) div clusterCount[i]);
            APalette[i].G := Byte((clusterG[i] + clusterCount[i] div 2) div clusterCount[i]);
            APalette[i].B := Byte((clusterB[i] + clusterCount[i] div 2) div clusterCount[i]);
          end;
    end;
end;
procedure BuildColorLUT(const APalette: TGIFColorArray; APaletteCount: Integer;
  out ALut: TBytes);
var
  bin, r5, g5, b5, r, g, b, i, best, bestDist, d: Integer;
begin
  SetLength(ALut, GIFHistBins);
  if APaletteCount <= 0 then
    begin
      FillChar(ALut[0], GIFHistBins, 0);
      Exit;
    end;
  bin := 0;
  while bin < GIFHistBins do
    begin
      r5 := (bin shr 10) and 31;
      g5 := (bin shr 5) and 31;
      b5 := bin and 31;
      r := (r5 shl 3) + 4;
      g := (g5 shl 3) + 4;
      b := (b5 shl 3) + 4;
      if r > 255 then r := 255;
      if g > 255 then g := 255;
      if b > 255 then b := 255;
      best := 0;
      bestDist := MaxInt;
      i := 0;
      while i < APaletteCount do
        begin
          d := GIFColorDistance(r, g, b, APalette[i].R, APalette[i].G, APalette[i].B);
          if d < bestDist then
            begin
              bestDist := d;
              best := i;
              if d = 0 then
                Break;
            end;
          Inc(i);
        end;
      ALut[bin] := Byte(best);
      Inc(bin);
    end;
end;

{ ---------------------------------------------------------------- writer }

constructor TGIFEncoder.Create;
begin
  inherited Create;
  SetDefaults;
  Reset;
end;

destructor TGIFEncoder.Destroy;
begin
  Reset;
  inherited Destroy;
end;

procedure TGIFEncoder.SetDefaults;
begin
  FOptions.MaxColors := 256;
  FOptions.Dither := False;
  FOptions.OptimizeFrames := True;
  FOptions.Interlaced := False;
  FOptions.LoopCount := 0;
  FOptions.AlphaThreshold := 128;
  FOptions.Comment := '';
end;

procedure TGIFEncoder.Reset;
begin
  FCanvasWidth := 0;
  FCanvasHeight := 0;
  FFrameCount := 0;
  FFramesBuf := nil;
  FFramesLen := 0;
  FPrevPixels := nil;
  FHasPrev := False;
  FGlobalColors := nil;
  FGlobalColorCount := 0;
  FGlobalTableSize := 0;
  FHasGlobal := False;
end;

procedure TGIFEncoder.AppendFrameByte(B: Byte);
var
  newCap: Integer;
begin
  if FFramesLen >= Length(FFramesBuf) then
    begin
      newCap := Length(FFramesBuf);
      if newCap < 4096 then
        newCap := 4096
      else
        Inc(newCap, newCap);
      SetLength(FFramesBuf, newCap);
    end;
  FFramesBuf[FFramesLen] := B;
  Inc(FFramesLen);
end;

procedure TGIFEncoder.AppendFrameBytes(const AData: TBytes; AOffset, ACount: Integer);
var
  i: Integer;
begin
  i := 0;
  while i < ACount do
    begin
      AppendFrameByte(AData[AOffset + i]);
      Inc(i);
    end;
end;

procedure TGIFEncoder.AppendFrameU16(AValue: Integer);
begin
  AppendFrameByte(Byte(AValue and $FF));
  AppendFrameByte(Byte((AValue shr 8) and $FF));
end;

procedure TGIFEncoder.AppendFrameSubBlocks(const AData: TBytes);
var
  p, n: Integer;
begin
  p := 0;
  while p < Length(AData) do
    begin
      n := Length(AData) - p;
      if n > 255 then
        n := 255;
      AppendFrameByte(Byte(n));
      AppendFrameBytes(AData, p, n);
      Inc(p, n);
    end;
  AppendFrameByte(0);
end;

procedure TGIFEncoder.AppendFramePalette(const APalette: TGIFColorArray;
  ATableSize: Integer);
var
  i: Integer;
  c: TGIFColor;
begin
  i := 0;
  while i < ATableSize do
    begin
      if i < Length(APalette) then
        c := APalette[i]
      else
        begin
          c.R := 0;
          c.G := 0;
          c.B := 0;
        end;
      AppendFrameByte(c.R);
      AppendFrameByte(c.G);
      AppendFrameByte(c.B);
      Inc(i);
    end;
end;

procedure TGIFEncoder.AddFrame(ARaster: TMRaster; ADelayCs: Integer);
var
  w, h, x, y, idx, total, cropL, cropT, cropW, cropH, minX, minY, maxX, maxY: Integer;
  cur, cropPixels: array of TRColor;
  mask: TBytes;
  row: PRColorArray;
  c: TRColor;
  r, g, b, a: Byte;
  maxColors, limit, paletteCount, tableSize, minCodeSize: Integer;
  palette: TGIFColorArray;
  exact, needTransparent, useLocal: Boolean;
  transIndex: Integer;
  cropIdx: Integer;
  prevIdx: Integer;
  indices: TBytes;
  lut: TBytes;
  // exact palette hash map
  mapKeys: array of LongWord;
  mapVals: array of Integer;
  mapUsed: TBytes;
  mapCap, mapMask, hh, ci: Integer;
  // dithering error buffers
  errCurR, errCurG, errCurB, errNextR, errNextG, errNextB: array of Double;
  arR, arG, arB, eR, eG, eB: Double;
  adjR, adjG, adjB, pR, pG, pB: Integer;
  palIdx: Integer;
  // LZW and frame block
  lzw: TBytes;
  inter: TBytes;
  pass, py, srcY, dstPos, rowBytes: Integer;
  delay: Integer;
  packByte: Byte;
  tableBits: Byte;
  sameColors: Boolean;
  colorIdx: Integer;

  function MapColor(const AColor: TRColor): Integer;
  var
    key: LongWord;
    h2: LongWord;
  begin
    if exact then
      begin
        key := AColor;
        h2 := LongWord((UInt64(key) * 40503) shr 7) and LongWord(mapMask);
        while mapUsed[h2] <> 0 do
          begin
            if mapKeys[h2] = key then
              begin
                Result := mapVals[h2];
                Exit;
              end;
            h2 := (h2 + 1) and LongWord(mapMask);
          end;
        Result := 0; // should never happen for exact palettes
        Exit;
      end;
    Result := lut[ColorBinOf(AColor)];
  end;

begin
  if ARaster = nil then
    raise EGIFError.Create('GIF encode: raster is nil');
  w := ARaster.Width;
  h := ARaster.Height;
  if (w <= 0) or (h <= 0) then
    raise EGIFError.CreateFmt('GIF encode: invalid raster size %dx%d', [w, h]);
  if (w > 65535) or (h > 65535) then
    raise EGIFError.CreateFmt('GIF encode: size %dx%d exceeds 65535 GIF limit', [w, h]);

  if FFrameCount = 0 then
    begin
      FCanvasWidth := w;
      FCanvasHeight := h;
    end
  else if (w <> FCanvasWidth) or (h <> FCanvasHeight) then
    raise EGIFError.CreateFmt('GIF encode: frame size %dx%d differs from canvas %dx%d',
      [w, h, FCanvasWidth, FCanvasHeight]);

  delay := ADelayCs;
  if delay < 0 then
    delay := 0;
  if delay > 65535 then
    delay := 65535;

  total := w * h;
  SetLength(cur, total);
  for y := 0 to h - 1 do
    begin
      row := ARaster.ScanLine[y];
      idx := y * w;
      for x := 0 to w - 1 do
        cur[idx + x] := row^[x];
    end;

  { ---- Determine crop rectangle. ---- }
  cropL := 0;
  cropT := 0;
  cropW := w;
  cropH := h;
  if FOptions.OptimizeFrames and FHasPrev then
    begin
      minX := w;
      minY := h;
      maxX := -1;
      maxY := -1;
      for y := 0 to h - 1 do
        begin
          idx := y * w;
          for x := 0 to w - 1 do
            if cur[idx + x] <> FPrevPixels[idx + x] then
              begin
                if x < minX then minX := x;
                if x > maxX then maxX := x;
                if y < minY then minY := y;
                if y > maxY then maxY := y;
              end;
        end;
      if maxX < 0 then
        begin
          { Identical frame: emit a 1x1 transparent frame to keep the delay. }
          cropL := 0;
          cropT := 0;
          cropW := 1;
          cropH := 1;
        end
      else
        begin
          cropL := minX;
          cropT := minY;
          cropW := maxX - minX + 1;
          cropH := maxY - minY + 1;
        end;
    end;

  SetLength(cropPixels, cropW * cropH);
  SetLength(mask, cropW * cropH);
  needTransparent := False;
  for y := 0 to cropH - 1 do
    begin
      for x := 0 to cropW - 1 do
        begin
          cropIdx := y * cropW + x;
          prevIdx := (cropT + y) * w + (cropL + x);
          c := cur[prevIdx];
          SplitColor(c, r, g, b, a);
          if FOptions.OptimizeFrames and FHasPrev and
            (c = FPrevPixels[prevIdx]) then
            begin
              cropPixels[cropIdx] := c;
              mask[cropIdx] := 0;
              needTransparent := True;
            end
          else if a < FOptions.AlphaThreshold then
            begin
              cropPixels[cropIdx] := c;
              mask[cropIdx] := 0;
              needTransparent := True;
            end
          else
            begin
              { Opaque pixels are normalized to alpha 255 so palette and
                lookup keys depend on RGB only. }
              cropPixels[cropIdx] := c or (LongWord($FF) shl 24);
              mask[cropIdx] := 1;
            end;
        end;
    end;

  maxColors := FOptions.MaxColors;
  if maxColors < 2 then
    maxColors := 2;
  if maxColors > GIFMaxColors then
    maxColors := GIFMaxColors;
  limit := maxColors;
  if needTransparent then
    Dec(limit);
  if limit < 1 then
    limit := 1;

  BuildPalette(cropPixels, mask, cropW * cropH, limit, palette, paletteCount, exact);

  if paletteCount <= 0 then
    begin
      { Entire frame is transparent. }
      needTransparent := True;
      paletteCount := 0;
      tableSize := 2;
      transIndex := 0;
    end
  else
    begin
      if needTransparent then
        transIndex := paletteCount
      else
        transIndex := GIFNoTransparent;
      tableSize := 2;
      if needTransparent then
        limit := paletteCount + 1
      else
        limit := paletteCount;
      while tableSize < limit do
        tableSize := tableSize * 2;
    end;

  { Decide whether this frame can reuse the global color table. }
  useLocal := False;
  if FFrameCount = 0 then
    useLocal := False
  else
    begin
      sameColors := (paletteCount = FGlobalColorCount);
      if sameColors then
        begin
          colorIdx := 0;
          while colorIdx < paletteCount do
            begin
              if (palette[colorIdx].R <> FGlobalColors[colorIdx].R) or
                (palette[colorIdx].G <> FGlobalColors[colorIdx].G) or
                (palette[colorIdx].B <> FGlobalColors[colorIdx].B) then
                begin
                  sameColors := False;
                  Break;
                end;
              Inc(colorIdx);
            end;
        end;
      if not sameColors then
        useLocal := True
      else if needTransparent and (transIndex >= FGlobalTableSize) then
        useLocal := True
      else
        tableSize := FGlobalTableSize;
    end;

  if FFrameCount = 0 then
    begin
      FHasGlobal := True;
      FGlobalColorCount := paletteCount;
      FGlobalTableSize := tableSize;
      SetLength(FGlobalColors, tableSize);
      colorIdx := 0;
      while colorIdx < tableSize do
        begin
          if colorIdx < paletteCount then
            FGlobalColors[colorIdx] := palette[colorIdx]
          else
            begin
              FGlobalColors[colorIdx].R := 0;
              FGlobalColors[colorIdx].G := 0;
              FGlobalColors[colorIdx].B := 0;
            end;
          Inc(colorIdx);
        end;
    end;

  minCodeSize := 1;
  while (1 shl minCodeSize) < tableSize do
    Inc(minCodeSize);
  if minCodeSize < 2 then
    minCodeSize := 2;

  { ---- Map pixels to palette indices. ---- }
  SetLength(indices, cropW * cropH);
  if exact then
    begin
      mapCap := 1024;
      while mapCap < paletteCount * 4 do
        Inc(mapCap, mapCap);
      mapMask := mapCap - 1;
      SetLength(mapKeys, mapCap);
      SetLength(mapVals, mapCap);
      SetLength(mapUsed, mapCap);
      FillChar(mapUsed[0], mapCap, 0);
      ci := 0;
      while ci < paletteCount do
        begin
          { Recover the exact RGB source color of this palette entry: the
            palette is exact, so palette colors are the source colors. }
          { TRColor memory layout is B, G, R, A. }
          c := LongWord(palette[ci].B) or (LongWord(palette[ci].G) shl 8) or
            (LongWord(palette[ci].R) shl 16) or (LongWord($FF) shl 24);
          hh := Integer(LongWord((UInt64(c) * 40503) shr 7) and LongWord(mapMask));
          while mapUsed[hh] <> 0 do
            hh := (hh + 1) and mapMask;
          mapUsed[hh] := 1;
          mapKeys[hh] := c;
          mapVals[hh] := ci;
          Inc(ci);
        end;

      cropIdx := 0;
      while cropIdx < cropW * cropH do
        begin
          if mask[cropIdx] = 0 then
            indices[cropIdx] := Byte(transIndex)
          else
            begin
              { cropPixels already carries opaque alpha 255 }
              indices[cropIdx] := Byte(MapColor(cropPixels[cropIdx]));
            end;
          Inc(cropIdx);
        end;
    end
  else if paletteCount <= 0 then
    begin
      FillChar(indices[0], cropW * cropH, Byte(transIndex));
    end
  else if FOptions.Dither then
    begin
      BuildColorLUT(palette, paletteCount, lut);
      SetLength(errCurR, cropW + 2);
      SetLength(errCurG, cropW + 2);
      SetLength(errCurB, cropW + 2);
      SetLength(errNextR, cropW + 2);
      SetLength(errNextG, cropW + 2);
      SetLength(errNextB, cropW + 2);
      FillChar(errCurR[0], (cropW + 2) * SizeOf(Double), 0);
      FillChar(errCurG[0], (cropW + 2) * SizeOf(Double), 0);
      FillChar(errCurB[0], (cropW + 2) * SizeOf(Double), 0);
      for y := 0 to cropH - 1 do
        begin
          FillChar(errNextR[0], (cropW + 2) * SizeOf(Double), 0);
          FillChar(errNextG[0], (cropW + 2) * SizeOf(Double), 0);
          FillChar(errNextB[0], (cropW + 2) * SizeOf(Double), 0);
          for x := 0 to cropW - 1 do
            begin
              cropIdx := y * cropW + x;
              if mask[cropIdx] = 0 then
                begin
                  indices[cropIdx] := Byte(transIndex);
                  Continue;
                end;
              SplitColor(cropPixels[cropIdx], r, g, b, a);
              arR := r + errCurR[x + 1];
              arG := g + errCurG[x + 1];
              arB := b + errCurB[x + 1];
              adjR := Round(arR);
              adjG := Round(arG);
              adjB := Round(arB);
              if adjR < 0 then adjR := 0;
              if adjR > 255 then adjR := 255;
              if adjG < 0 then adjG := 0;
              if adjG > 255 then adjG := 255;
              if adjB < 0 then adjB := 0;
              if adjB > 255 then adjB := 255;
              palIdx := lut[ColorBin(adjR, adjG, adjB)];
              indices[cropIdx] := Byte(palIdx);
              pR := palette[palIdx].R;
              pG := palette[palIdx].G;
              pB := palette[palIdx].B;
              eR := arR - pR;
              eG := arG - pG;
              eB := arB - pB;
              { Floyd-Steinberg weights: right 7/16, down-left 3/16,
                down 5/16, down-right 1/16. }
              errCurR[x + 2] := errCurR[x + 2] + eR * 7 / 16;
              errCurG[x + 2] := errCurG[x + 2] + eG * 7 / 16;
              errCurB[x + 2] := errCurB[x + 2] + eB * 7 / 16;
              errNextR[x] := errNextR[x] + eR * 3 / 16;
              errNextG[x] := errNextG[x] + eG * 3 / 16;
              errNextB[x] := errNextB[x] + eB * 3 / 16;
              errNextR[x + 1] := errNextR[x + 1] + eR * 5 / 16;
              errNextG[x + 1] := errNextG[x + 1] + eG * 5 / 16;
              errNextB[x + 1] := errNextB[x + 1] + eB * 5 / 16;
              errNextR[x + 2] := errNextR[x + 2] + eR * 1 / 16;
              errNextG[x + 2] := errNextG[x + 2] + eG * 1 / 16;
              errNextB[x + 2] := errNextB[x + 2] + eB * 1 / 16;
            end;
          Move(errNextR[0], errCurR[0], (cropW + 2) * SizeOf(Double));
          Move(errNextG[0], errCurG[0], (cropW + 2) * SizeOf(Double));
          Move(errNextB[0], errCurB[0], (cropW + 2) * SizeOf(Double));
        end;
    end
  else
    begin
      BuildColorLUT(palette, paletteCount, lut);
      cropIdx := 0;
      while cropIdx < cropW * cropH do
        begin
          if mask[cropIdx] = 0 then
            indices[cropIdx] := Byte(transIndex)
          else
            indices[cropIdx] := lut[ColorBinOf(cropPixels[cropIdx])];
          Inc(cropIdx);
        end;
    end;

  { ---- Interlace reordering (encoder side, inverse of decoder). ---- }
  if FOptions.Interlaced then
    begin
      SetLength(inter, cropW * cropH);
      rowBytes := cropW;
      dstPos := 0;
      for pass := 0 to 3 do
        begin
          case pass of
            0: begin srcY := 0; py := 8; end;
            1: begin srcY := 4; py := 8; end;
            2: begin srcY := 2; py := 4; end;
          else
            begin srcY := 1; py := 2; end;
          end;
          while srcY < cropH do
            begin
              Move(indices[srcY * cropW], inter[dstPos], rowBytes);
              Inc(dstPos, rowBytes);
              Inc(srcY, py);
            end;
        end;
      indices := inter;
    end;

  { ---- Emit frame block: GCE + Image Descriptor + LZW data. ---- }
  { Graphic Control Extension: disposal = keep (1), transparency bit when used. }
  packByte := $04; // (1 shl 2): do not dispose
  if needTransparent then
    packByte := packByte or $01;
  AppendFrameByte($21);
  AppendFrameByte($F9);
  AppendFrameByte(4);
  AppendFrameByte(packByte);
  AppendFrameU16(delay);
  if needTransparent then
    AppendFrameByte(Byte(transIndex))
  else
    AppendFrameByte(0);
  AppendFrameByte(0);

  { Image Descriptor. }
  tableBits := GIFPackedFromPaletteSize(tableSize);
  packByte := tableBits;
  if useLocal then
    packByte := packByte or $80;
  if FOptions.Interlaced then
    packByte := packByte or $40;
  AppendFrameByte($2C);
  AppendFrameU16(cropL);
  AppendFrameU16(cropT);
  AppendFrameU16(cropW);
  AppendFrameU16(cropH);
  AppendFrameByte(packByte);
  if useLocal then
    AppendFramePalette(palette, tableSize);

  lzw := GIFLZWEncode(indices, minCodeSize);
  AppendFrameByte(Byte(minCodeSize));
  AppendFrameSubBlocks(lzw);

  { ---- Remember this frame as the new previous canvas. ---- }
  if Length(FPrevPixels) <> total then
    SetLength(FPrevPixels, total);
  Move(cur[0], FPrevPixels[0], total * SizeOf(TRColor));
  FHasPrev := True;
  Inc(FFrameCount);
end;

function TGIFEncoder.EncodeToBytes: TBytes;
var
  buf: TBytes;
  len, cap: Integer;
  i: Integer;
  s: string;
  n, k: Integer;
  packByte: Byte;
  tableBits: Byte;

  procedure PutByte(V: Byte);
  begin
    if len >= cap then
      begin
        if cap < 4096 then
          cap := 4096
        else
          Inc(cap, cap);
        SetLength(buf, cap);
      end;
    buf[len] := V;
    Inc(len);
  end;

  procedure PutU16(V: Integer);
  begin
    PutByte(Byte(V and $FF));
    PutByte(Byte((V shr 8) and $FF));
  end;

  procedure PutStr(const S8: AnsiString);
  var
    k: Integer;
  begin
    k := 1;
    while k <= Length(S8) do
      begin
        PutByte(Byte(S8[k]));
        Inc(k);
      end;
  end;

begin
  if FFrameCount <= 0 then
    raise EGIFError.Create('GIF encode: no frames were added');
  buf := nil;
  len := 0;
  cap := 0;

  { Header + logical screen descriptor. }
  PutStr('GIF89a');
  PutU16(FCanvasWidth);
  PutU16(FCanvasHeight);
  tableBits := GIFPackedFromPaletteSize(FGlobalTableSize);
  packByte := $80 or $70 or tableBits; // GCT present, 8-bit color resolution
  PutByte(packByte);
  PutByte(0); // background color index
  PutByte(0); // pixel aspect ratio

  { Global color table. }
  i := 0;
  while i < FGlobalTableSize do
    begin
      PutByte(FGlobalColors[i].R);
      PutByte(FGlobalColors[i].G);
      PutByte(FGlobalColors[i].B);
      Inc(i);
    end;

  { NETSCAPE2.0 looping extension. }
  if FOptions.LoopCount >= 0 then
    begin
      PutByte($21);
      PutByte($FF);
      PutByte($0B);
      PutStr('NETSCAPE2.0');
      PutByte($03);
      PutByte($01);
      PutU16(FOptions.LoopCount and $FFFF);
      PutByte($00);
    end;

  { Optional comment extension. }
  if FOptions.Comment <> '' then
    begin
      PutByte($21);
      PutByte($FE);
      s := FOptions.Comment;
      i := 1;
      while i <= Length(s) do
        begin
          n := Length(s) - i + 1;
          if n > 255 then
            n := 255;
          PutByte(Byte(n));
          k := 0;
          while k < n do
            begin
              PutByte(Byte(Ord(s[i + k]) and $FF));
              Inc(k);
            end;
          Inc(i, n);
        end;
      PutByte(0);
    end;
  { Frame blocks. }
  i := 0;
  while i < FFramesLen do
    begin
      PutByte(FFramesBuf[i]);
      Inc(i);
    end;

  { Trailer. }
  PutByte($3B);

  SetLength(buf, len);
  Result := buf;
end;

procedure TGIFEncoder.SaveToStream(AStream: TStream);
var
  data: TBytes;
begin
  if AStream = nil then
    raise EGIFError.Create('GIF encode: output stream is nil');
  data := EncodeToBytes;
  if Length(data) > 0 then
    AStream.WriteBuffer(data[0], Length(data));
end;

procedure TGIFEncoder.SaveToFile(const AFileName: string);
var
  fs: TFileStream;
  data: TBytes;
begin
  data := EncodeToBytes;
  fs := TFileStream.Create(AFileName, fmCreate);
  try
    if Length(data) > 0 then
      fs.WriteBuffer(data[0], Length(data));
  finally
    fs.Free;
  end;
end;

function EncodeRasterToGIFBytes(ARaster: TMRaster; ADelayCs: Integer;
  ADither: Boolean): TBytes;
var
  enc: TGIFEncoder;
  opt: TGIFEncoderOptions;
begin
  enc := TGIFEncoder.Create;
  try
    opt := enc.Options;
    opt.Dither := ADither;
    opt.LoopCount := -1;;
    enc.Options := opt;
    enc.AddFrame(ARaster, ADelayCs);
    Result := enc.EncodeToBytes;
  finally
    DisposeObject(enc);
  end;
end;

procedure SaveRasterAsGIFFile(const AFileName: string; ARaster: TMRaster;
  ADelayCs: Integer; ADither: Boolean);
var
  data: TBytes;
  fs: TFileStream;
begin
  data := EncodeRasterToGIFBytes(ARaster, ADelayCs, ADither);
  fs := TFileStream.Create(AFileName, fmCreate);
  try
    if Length(data) > 0 then
      fs.WriteBuffer(data[0], Length(data));
  finally
    fs.Free;
  end;
end;

function SaveRastersAsGIFFile(const AFileName: string;
  const ARasters: array of TMRaster; ADelayCs: Integer; ALoopCount: Integer;
  ADither: Boolean): Int64;
var
  enc: TGIFEncoder;
  opt: TGIFEncoderOptions;
  i: Integer;
  data: TBytes;
  fs: TFileStream;
begin
  enc := TGIFEncoder.Create;
  try
    opt := enc.Options;
    opt.Dither := ADither;
    opt.LoopCount := ALoopCount;;
    enc.Options := opt;
    i := 0;
    while i <= High(ARasters) do
      begin
        enc.AddFrame(ARasters[i], ADelayCs);
        Inc(i);
      end;
    data := enc.EncodeToBytes;
  finally
    DisposeObject(enc);
  end;
  fs := TFileStream.Create(AFileName, fmCreate);
  try
    if Length(data) > 0 then
      fs.WriteBuffer(data[0], Length(data));
  finally
    fs.Free;
  end;
  Result := Length(data);
end;

end.