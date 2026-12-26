{ GIF87a / GIF89a decoder and animation compositor - pure Pascal.

  Parses the full block structure of the format:
    - header + logical screen descriptor + optional global color table
    - Graphic Control Extension (disposal, delay, user input, transparency)
    - Comment Extension (0xFE) and Application Extension (NETSCAPE2.0 loop)
    - Plain Text Extension (skipped) and unknown extensions (skipped safely)
    - Image Descriptor with optional local color table, LZW minimum code size,
      data sub-blocks, and 4-pass Adam7-style GIF interlacing
    - trailer (0x3B); anything after the trailer is ignored

  Frame pixels are LZW-decoded with MediaKit.GIF.LZW and composited onto a
  logical screen canvas honouring disposal methods 0..3. Rendered frames are
  returned as Z.MemoryRaster.TMRaster (32-bit RGBA), so callers can save,
  scale, blend or display them with the Z raster stack.

  Typical usage:

    Dec := TGIFDecoder.Create;
    try
      Dec.LoadFromFile('anim.gif');
      for i := 0 to Dec.FrameCount - 1 do
        begin
          Dec.RenderFrame(i, Raster);   // full composited frame i
          // use Raster ...
        end;
    finally
      DisposeObject(Dec);
    end; }
unit MediaKit.GIF.Decoder;

{$DEFINE FPC_DELPHI_MODE}
{$I ..\dep\Z.Define.inc}
{$POINTERMATH ON}

interface

uses
  SysUtils, Classes, Z.Core, Z.MemoryRaster, Z.Agg.Color32,
  MediaKit.GIF.Types, MediaKit.GIF.LZW;

type
  { Internal parsed frame record: metadata + the payload bytes needed to
    LZW-decode the image on demand. }
  TGIFFrameData = record
    Info: TGIFFrameInfo;
    LocalPalette: TGIFColorArray;
    LocalPaletteCount: Integer;
    MinCodeSize: Integer;
    Data: TBytes;
  end;

  { Random-access GIF decoder with an incremental compositing cache: frames
    rendered in ascending order (0,1,2,...) are decoded once; jumping back or
    skipping ahead replays the disposal chain from frame 0. }
  TGIFDecoder = class(TCore_Object_Intermediate)
  private
    FLoaded: Boolean;
    FInfo: TGIFInfo;
    FData: TBytes;
    FGlobalPalette: TGIFColorArray;
    FGlobalPaletteCount: Integer;
    FCommentRaw: TBytes;
    FFrames: array of TGIFFrameData;
    FTransparentBackground: Boolean;
    FCanvas: array of TRColor;
    FSaveCanvas: array of TRColor;
    FStateIndex: Integer;
    procedure ResetComposition;
    procedure CheckIndex(AIndex: Integer);
    procedure CheckLoaded;
    procedure ParseMemory;
    procedure InitCanvas;
    function CanvasBackground: TRColor;
    procedure WriteCanvasToRaster(ADest: TMRaster);
    procedure ApplyFrame(AIndex: Integer; ADest: TMRaster);
    function Deinterlace(const ASrc: TBytes; AW, AH: Integer): TBytes;
  public
    constructor Create;
    destructor Destroy; override;

    procedure Clear;
    procedure LoadFromMemory(const AData: TBytes);
    procedure LoadFromStream(AStream: TStream);
    procedure LoadFromFile(const AFileName: string);

    property Loaded: Boolean read FLoaded;
    property Info: TGIFInfo read FInfo;
    property Version: TGIFVersion read FInfo.Version;
    property Width: Integer read FInfo.Width;
    property Height: Integer read FInfo.Height;
    property FrameCount: Integer read FInfo.FrameCount;
    property LoopCount: Integer read FInfo.LoopCount;
    property HasLoopExtension: Boolean read FInfo.HasLoopExtension;
    property Comment: string read FInfo.Comment;
    property Application: string read FInfo.Application;

    { When False (default) the canvas starts with the GCT background color and
      disposal 2 restores that color. When True the canvas starts fully
      transparent and disposal 2 clears the rectangle to transparent (the
      behaviour most screen-capture / sticker workflows expect). }
    property TransparentBackground: Boolean read FTransparentBackground
      write FTransparentBackground;

    function FrameInfo(AIndex: Integer): TGIFFrameInfo;
    { Raw palette index bytes for one frame in top-down, de-interlaced order
      (Width * Height entries). Useful for tests and analysis tools. }
    function DecodeIndices(AIndex: Integer): TBytes;
    function FramePalette(AIndex: Integer): TGIFColorArray;
    function GlobalPalette: TGIFColorArray;

    { Composite frame AIndex onto the logical screen and write the result to
      ADest (ADest is resized to Width x Height). }
    procedure RenderFrame(AIndex: Integer; ADest: TMRaster);
    { Same as RenderFrame but returns a newly created raster owned by caller. }
    function RenderFrameRaster(AIndex: Integer): TMRaster;
  end;

implementation

constructor TGIFDecoder.Create;
begin
  inherited Create;
  { Default: pixels never painted by any frame keep alpha 0, matching the
    behaviour of PNG-style RGBA consumers (Pillow, browsers). Set the property
    to False to get the opaque GIF background color instead. }
  FTransparentBackground := True;
  Clear;
end;

destructor TGIFDecoder.Destroy;
begin
  Clear;
  inherited Destroy;
end;

procedure TGIFDecoder.Clear;
begin
  FInfo.Version := gvGIF87a;
  FInfo.Width := 0;
  FInfo.Height := 0;
  FInfo.HasGlobalPalette := False;
  FInfo.GlobalPaletteSize := 0;
  FInfo.BackgroundIndex := 0;
  FInfo.AspectRatio := 0;
  FInfo.FrameCount := 0;
  FInfo.HasLoopExtension := False;
  FInfo.LoopCount := 0;
  FInfo.TotalDelayCs := 0;
  FInfo.Comment := '';
  FInfo.Application := '';
  FLoaded := False;
  FData := nil;
  FGlobalPalette := nil;
  FGlobalPaletteCount := 0;
  FCommentRaw := nil;
  SetLength(FFrames, 0);
  FStateIndex := -1;
  SetLength(FCanvas, 0);
  SetLength(FSaveCanvas, 0);
end;

procedure TGIFDecoder.CheckLoaded;
begin
  if not FLoaded then
    raise EGIFError.Create('GIF: no image loaded');
end;

procedure TGIFDecoder.CheckIndex(AIndex: Integer);
begin
  if (AIndex < 0) or (AIndex >= Length(FFrames)) then
    raise EGIFError.CreateFmt('GIF: frame index %d out of range (0..%d)',
      [AIndex, Length(FFrames) - 1]);
end;

procedure TGIFDecoder.ResetComposition;
begin
  FStateIndex := -1;
  SetLength(FCanvas, 0);
  SetLength(FSaveCanvas, 0);
end;

procedure TGIFDecoder.LoadFromMemory(const AData: TBytes);
begin
  Clear;
  if Length(AData) < 13 then
    raise EGIFError.Create('GIF: data is too short for a header');
  FData := Copy(AData, 0, Length(AData));
  try
    ParseMemory;
  except
    Clear;
    raise;
  end;
  FLoaded := True;
end;

procedure TGIFDecoder.LoadFromStream(AStream: TStream);
var
  buf: TBytes;
  n: Int64;
begin
  if AStream = nil then
    raise EGIFError.Create('GIF: source stream is nil');
  n := AStream.Size - AStream.Position;
  if n < 0 then
    n := 0;
  SetLength(buf, n);
  if n > 0 then
    begin
      AStream.ReadBuffer(buf[0], n);
    end;
  LoadFromMemory(buf);
end;

procedure TGIFDecoder.LoadFromFile(const AFileName: string);
var
  fs: TFileStream;
begin
  if not FileExists(AFileName) then
    raise EGIFError.CreateFmt('GIF: file not found: %s', [AFileName]);
  fs := TFileStream.Create(AFileName, fmOpenRead or fmShareDenyWrite);
  try
    LoadFromStream(fs);
  finally
    fs.Free;
  end;
end;

procedure TGIFDecoder.ParseMemory;
var
  pos, len: Integer;
  sig: AnsiString;
  packByte, b: Byte;
  bgIndex, aspect: Integer;
  gctFlag: Boolean;
  gctSize: Integer;
  // pending Graphic Control Extension state
  pendingHasGCE: Boolean;
  pendingDelay: Integer;
  pendingDisposal: TGIFDisposalMethod;
  pendingUserInput: Boolean;
  pendingTransparent: Boolean;
  pendingTransIndex: Integer;
  // extension scratch
  labelByte, sz: Integer;
  packedByte: Byte;
  delayVal, transVal: Integer;
  appSize, appLen, i, rawLen: Integer;
  appId, rawData: TBytes;
  idStr: string;
  // image descriptor fields
  left, top, iw, ih, localSize, minCodeSize, dataLen: Integer;
  localFlag, interlaced: Boolean;
  vpacked: Byte;
  frameData: TGIFFrameData;
  frameDataBytes: TBytes;
  pframe: Integer;
  lct: TGIFColorArray;
  dispVal: Integer;

  procedure Fail(const AMsg: string);
  begin
    raise EGIFError.Create('GIF: ' + AMsg);
  end;

  function GetByte(var P: Integer): Byte;
  begin
    if (P < 0) or (P >= len) then
      Fail('unexpected end of file');
    Result := FData[P];
    Inc(P);
  end;

  function GetU16(var P: Integer): Integer;
  begin
    if (P < 0) or (P + 2 > len) then
      Fail('unexpected end of file in a 16-bit field');
    Result := Integer(FData[P]) or (Integer(FData[P + 1]) shl 8);
    Inc(P, 2);
  end;

  procedure SkipSubBlocks(var P: Integer);
  var
    sz: Integer;
  begin
    while True do
      begin
        sz := GetByte(P);
        if sz = 0 then
          Break;
        if P + sz > len then
          Fail('sub-block payload exceeds file size');
        Inc(P, sz);
      end;
  end;

  procedure ReadSubBlocks(var P: Integer; var AOut: TBytes; out ACount: Integer);
  var
    sz, newLen, cap: Integer;
  begin
    ACount := 0;
    cap := 0;
    while True do
      begin
        sz := GetByte(P);
        if sz = 0 then
          Break;
        if P + sz > len then
          Fail('sub-block payload exceeds file size');
        newLen := ACount + sz;
        if newLen > cap then
          begin
            if cap < 256 then
              cap := 256
            else
              Inc(cap, cap);
            while cap < newLen do
              Inc(cap, cap);
            SetLength(AOut, cap);
          end;
        Move(FData[P], AOut[ACount], sz);
        Inc(ACount, sz);
        Inc(P, sz);
      end;
    SetLength(AOut, ACount);
  end;

  procedure AppendCommentData(const ABuf: TBytes; ACount: Integer);
  var
    oldLen: Integer;
  begin
    if ACount <= 0 then
      Exit;
    oldLen := Length(FCommentRaw);
    if oldLen > 0 then
      begin
        SetLength(FCommentRaw, oldLen + 1);
        FCommentRaw[oldLen] := 10;
        Inc(oldLen);
      end;
    SetLength(FCommentRaw, oldLen + ACount);
    Move(ABuf[0], FCommentRaw[oldLen], ACount);
  end;

begin
  len := Length(FData);
  if len < 13 then
    Fail('file shorter than a GIF header');

  SetLength(sig, 6);
  Move(FData[0], sig[1], 6);
  if sig = 'GIF87a' then
    FInfo.Version := gvGIF87a
  else if sig = 'GIF89a' then
    FInfo.Version := gvGIF89a
  else
    Fail('bad signature (expected GIF87a or GIF89a)');

  pos := 6;
  FInfo.Width := GetU16(pos);
  FInfo.Height := GetU16(pos);
  if (FInfo.Width <= 0) or (FInfo.Height <= 0) then
    Fail('logical screen has zero width or height');
  packByte := GetByte(pos);
  bgIndex := GetByte(pos);
  aspect := GetByte(pos);

  gctFlag := (packByte and $80) <> 0;
  gctSize := GIFPaletteSizeFromPacked(packByte);
  FInfo.HasGlobalPalette := gctFlag;
  FInfo.BackgroundIndex := bgIndex;
  FInfo.AspectRatio := aspect;
  FInfo.GlobalPaletteSize := 0;
  FGlobalPaletteCount := 0;
  if gctFlag then
    begin
      if pos + gctSize * 3 > len then
        Fail('global color table exceeds file size');
      GIFReadPalette(FData, pos, gctSize, FGlobalPalette);
      Inc(pos, gctSize * 3);
      FGlobalPaletteCount := gctSize;
      FInfo.GlobalPaletteSize := gctSize;
      if FInfo.BackgroundIndex >= gctSize then
        FInfo.BackgroundIndex := 0;
    end;

  FInfo.LoopCount := 0;
  FInfo.HasLoopExtension := False;
  FInfo.TotalDelayCs := 0;
  FInfo.Comment := '';
  FInfo.Application := '';

  pendingHasGCE := False;
  pendingDelay := 0;
  pendingDisposal := gdmUnspecified;
  pendingUserInput := False;
  pendingTransparent := False;
  pendingTransIndex := GIFNoTransparent;

  while pos < len do
    begin
      b := GetByte(pos);
      if b = $3B then
        Break
      else if b = $21 then
        begin
          { Extension introducer: next byte is the label. }
          labelByte := GetByte(pos);
          case labelByte of
            $F9: { Graphic Control Extension }
              begin
                sz := GetByte(pos);
                if sz < 4 then
                  Fail('graphic control extension shorter than 4 bytes');
                if pos + sz > len then
                  Fail('graphic control extension truncated');
                packedByte := FData[pos];
                delayVal := Integer(FData[pos + 1]) or (Integer(FData[pos + 2]) shl 8);
                transVal := FData[pos + 3];
                Inc(pos, sz);
                SkipSubBlocks(pos);
                dispVal := (packedByte shr 2) and 7;
                case dispVal of
                  1: pendingDisposal := gdmKeep;
                  2: pendingDisposal := gdmRestoreBackground;
                  3: pendingDisposal := gdmRestorePrevious;
                else
                  pendingDisposal := gdmUnspecified;
                end;
                pendingUserInput := (packedByte and $02) <> 0;
                pendingTransparent := (packedByte and $01) <> 0;
                if pendingTransparent then
                  pendingTransIndex := transVal
                else
                  pendingTransIndex := GIFNoTransparent;
                pendingDelay := delayVal;
                pendingHasGCE := True;
              end;

            $FE: { Comment Extension }
              begin
                rawData := nil;
                rawLen := 0;
                ReadSubBlocks(pos, rawData, rawLen);
                AppendCommentData(rawData, rawLen);
              end;

            $FF: { Application Extension }
              begin
                appId := nil;
                rawData := nil;
                appLen := 0;
                appSize := GetByte(pos);
                if appSize > 0 then
                  begin
                    if pos + appSize > len then
                      Fail('application identifier truncated');
                    SetLength(appId, appSize);
                    Move(FData[pos], appId[0], appSize);
                    Inc(pos, appSize);
                  end;
                ReadSubBlocks(pos, rawData, appLen);
                idStr := '';
                i := 0;
                while i < Length(appId) do
                  begin
                    idStr := idStr + Chr(appId[i]);
                    Inc(i);
                  end;
                if FInfo.Application = '' then
                  FInfo.Application := idStr;
                if ((idStr = 'NETSCAPE2.0') or (idStr = 'ANIMEXTS1.0')) and
                  (appLen >= 3) and (rawData[0] = 1) then
                  begin
                    FInfo.HasLoopExtension := True;
                    FInfo.LoopCount := Integer(rawData[1]) or (Integer(rawData[2]) shl 8);
                  end;
              end;

            $01: { Plain Text Extension: header sub-block + text sub-blocks }
              begin
                sz := GetByte(pos);
                if pos + sz > len then
                  Fail('plain text header truncated');
                Inc(pos, sz);
                SkipSubBlocks(pos);
              end;
          else
            { Unknown extension label: skip its sub-blocks and continue. }
            SkipSubBlocks(pos);
          end;
        end
      else if b = $2C then
        begin
          { Image Descriptor. }
          left := GetU16(pos);
          top := GetU16(pos);
          iw := GetU16(pos);
          ih := GetU16(pos);
          vpacked := GetByte(pos);
          if (iw <= 0) or (ih <= 0) then
            Fail('image descriptor has zero width or height');
          localFlag := (vpacked and $80) <> 0;
          interlaced := (vpacked and $40) <> 0;
          localSize := GIFPaletteSizeFromPacked(vpacked);

          InitGIFFrameInfo(frameData.Info);
          frameData.Info.Left := left;
          frameData.Info.Top := top;
          frameData.Info.Width := iw;
          frameData.Info.Height := ih;
          frameData.Info.Interlaced := interlaced;
          frameData.Info.UsesLocalPalette := localFlag;
          frameData.Info.PixelCount := Int64(iw) * Int64(ih);
          lct := nil;
          frameData.LocalPalette := nil;
          frameData.LocalPaletteCount := 0;
          if localFlag then
            begin
              if pos + localSize * 3 > len then
                Fail('local color table exceeds file size');
              GIFReadPalette(FData, pos, localSize, lct);
              Inc(pos, localSize * 3);
              frameData.LocalPalette := lct;
              frameData.LocalPaletteCount := localSize;
              frameData.Info.PaletteSize := localSize;
            end
          else
            begin
              if not gctFlag then
                Fail('image has neither a local nor a global color table');
              frameData.Info.PaletteSize := FGlobalPaletteCount;
            end;

          minCodeSize := GetByte(pos);
          if (minCodeSize < 1) or (minCodeSize > 11) then
            Fail('invalid LZW minimum code size');
          frameData.MinCodeSize := minCodeSize;

          frameDataBytes := nil;
          dataLen := 0;
          ReadSubBlocks(pos, frameDataBytes, dataLen);
          frameData.Data := frameDataBytes;
          frameData.Info.CompressedSize := dataLen;

          if pendingHasGCE then
            begin
              frameData.Info.DelayCs := pendingDelay;
              frameData.Info.Disposal := pendingDisposal;
              frameData.Info.UserInput := pendingUserInput;
              frameData.Info.HasTransparency := pendingTransparent;
              frameData.Info.TransparentIndex := pendingTransIndex;
            end
          else
            begin
              frameData.Info.DelayCs := 0;
              frameData.Info.Disposal := gdmUnspecified;
              frameData.Info.UserInput := False;
              frameData.Info.HasTransparency := False;
              frameData.Info.TransparentIndex := GIFNoTransparent;
            end;
          { A GCE applies only to the next graphic block. }
          pendingHasGCE := False;
          pendingDelay := 0;
          pendingDisposal := gdmUnspecified;
          pendingUserInput := False;
          pendingTransparent := False;
          pendingTransIndex := GIFNoTransparent;

          FInfo.TotalDelayCs := FInfo.TotalDelayCs + frameData.Info.DelayCs;
          pframe := Length(FFrames);
          SetLength(FFrames, pframe + 1);
          FFrames[pframe] := frameData;
        end
      else
        Fail(Format('unknown block 0x%.2x at offset %d', [b, pos - 1]));
    end;

  if Length(FFrames) = 0 then
    Fail('file contains no image frames');
  FInfo.FrameCount := Length(FFrames);

  // Convert the raw Latin-1 comment bytes to a display string.
  FInfo.Comment := '';
  i := 0;
  while i < Length(FCommentRaw) do
    begin
      FInfo.Comment := FInfo.Comment + Chr(FCommentRaw[i]);
      Inc(i);
    end;

  // The parsed frames own their LZW payload now; release the raw file copy.
  FData := nil;
  ResetComposition;
end;

function TGIFDecoder.Deinterlace(const ASrc: TBytes; AW, AH: Integer): TBytes;
const
  PassStart: array [0 .. 3] of Integer = (0, 4, 2, 1);
  PassStep: array [0 .. 3] of Integer = (8, 8, 4, 2);
var
  dst: TBytes;
  pass, y, srcRow: Integer;
  srcOff, dstOff: Integer;
begin
  SetLength(dst, AW * AH);
  srcRow := 0;
  for pass := 0 to 3 do
    begin
      y := PassStart[pass];
      while y < AH do
        begin
          if srcRow >= AH then
            Break;
          srcOff := srcRow * AW;
          dstOff := y * AW;
          Move(ASrc[srcOff], dst[dstOff], AW);
          Inc(srcRow);
          Inc(y, PassStep[pass]);
        end;
    end;
  { Copy any rows the pass sequence did not cover (defensive, should be 0). }
  while srcRow < AH do
    begin
      srcOff := srcRow * AW;
      dstOff := srcRow * AW;
      if (srcOff < Length(ASrc)) and (dstOff + AW <= Length(dst)) then
        Move(ASrc[srcOff], dst[dstOff], AW);
      Inc(srcRow);
    end;
  Result := dst;
end;

function TGIFDecoder.DecodeIndices(AIndex: Integer): TBytes;
var
  f: TGIFFrameData;
  expected: Integer;
  raw: TBytes;
begin
  CheckLoaded;
  CheckIndex(AIndex);
  f := FFrames[AIndex];
  expected := f.Info.Width * f.Info.Height;
  if Length(f.Data) = 0 then
    raise EGIFError.CreateFmt('GIF: frame %d has no image data', [AIndex]);
  GIFLZWDecode(f.Data, 0, Length(f.Data), f.MinCodeSize, expected, raw);
  if Length(raw) < expected then
    raise EGIFError.CreateFmt('GIF: frame %d decoded %d pixels, expected %d',
      [AIndex, Length(raw), expected]);
  if Length(raw) > expected then
    SetLength(raw, expected);
  if f.Info.Interlaced then
    raw := Deinterlace(raw, f.Info.Width, f.Info.Height);
  Result := raw;
end;

function TGIFDecoder.FrameInfo(AIndex: Integer): TGIFFrameInfo;
begin
  CheckLoaded;
  CheckIndex(AIndex);
  Result := FFrames[AIndex].Info;
end;

function TGIFDecoder.FramePalette(AIndex: Integer): TGIFColorArray;
begin
  CheckLoaded;
  CheckIndex(AIndex);
  if FFrames[AIndex].Info.UsesLocalPalette then
    Result := Copy(FFrames[AIndex].LocalPalette, 0, FFrames[AIndex].LocalPaletteCount)
  else
    Result := Copy(FGlobalPalette, 0, FGlobalPaletteCount);
end;

function TGIFDecoder.GlobalPalette: TGIFColorArray;
begin
  Result := Copy(FGlobalPalette, 0, FGlobalPaletteCount);
end;

function TGIFDecoder.CanvasBackground: TRColor;
begin
  if FTransparentBackground or (not FInfo.HasGlobalPalette) or
    (FGlobalPaletteCount <= 0) then
    Result := 0
  else
    Result := RColor(FGlobalPalette[FInfo.BackgroundIndex].R,
      FGlobalPalette[FInfo.BackgroundIndex].G,
      FGlobalPalette[FInfo.BackgroundIndex].B, 255);
end;

procedure TGIFDecoder.InitCanvas;
var
  i, n: Integer;
  bg: TRColor;
begin
  n := FInfo.Width * FInfo.Height;
  SetLength(FCanvas, n);
  bg := CanvasBackground;
  i := 0;
  while i < n do
    begin
      FCanvas[i] := bg;
      Inc(i);
    end;
  SetLength(FSaveCanvas, 0);
end;

procedure TGIFDecoder.WriteCanvasToRaster(ADest: TMRaster);
var
  y, x, p: Integer;
  row: PRColorArray;
begin
  ADest.SetSize(FInfo.Width, FInfo.Height);
  for y := 0 to FInfo.Height - 1 do
    begin
      row := ADest.ScanLine[y];
      p := y * FInfo.Width;
      for x := 0 to FInfo.Width - 1 do
        row^[x] := FCanvas[p + x];
    end;
end;

procedure TGIFDecoder.ApplyFrame(AIndex: Integer; ADest: TMRaster);
var
  f: TGIFFrameData;
  ind: TBytes;
  pal: TGIFColorArray;
  palCount: Integer;
  frameW, frameH, x, y, dx, dy, idx, rowOff: Integer;
  c: TGIFColor;
  bg: TRColor;
begin
  f := FFrames[AIndex];
  ind := DecodeIndices(AIndex);
  frameW := f.Info.Width;
  frameH := f.Info.Height;

  if f.Info.Disposal = gdmRestorePrevious then
    begin
      SetLength(FSaveCanvas, Length(FCanvas));
      if Length(FCanvas) > 0 then
        Move(FCanvas[0], FSaveCanvas[0], Length(FCanvas) * SizeOf(TRColor));
    end;

  if f.Info.UsesLocalPalette then
    begin
      pal := f.LocalPalette;
      palCount := f.LocalPaletteCount;
    end
  else
    begin
      pal := FGlobalPalette;
      palCount := FGlobalPaletteCount;
    end;

  for y := 0 to frameH - 1 do
    begin
      dy := f.Info.Top + y;
      if (dy < 0) or (dy >= FInfo.Height) then
        Continue;
      rowOff := y * frameW;
      for x := 0 to frameW - 1 do
        begin
          dx := f.Info.Left + x;
          if (dx < 0) or (dx >= FInfo.Width) then
            Continue;
          idx := ind[rowOff + x];
          if f.Info.HasTransparency and (idx = f.Info.TransparentIndex) then
            Continue;
          if (idx < 0) or (idx >= palCount) then
            Continue;
          c := pal[idx];
          FCanvas[dy * FInfo.Width + dx] := RColor(c.R, c.G, c.B, 255);
        end;
    end;

  if ADest <> nil then
    WriteCanvasToRaster(ADest);

  case f.Info.Disposal of
    gdmRestoreBackground:
      begin
        bg := CanvasBackground;
        for y := 0 to frameH - 1 do
          begin
            dy := f.Info.Top + y;
            if (dy < 0) or (dy >= FInfo.Height) then
              Continue;
            for x := 0 to frameW - 1 do
              begin
                dx := f.Info.Left + x;
                if (dx < 0) or (dx >= FInfo.Width) then
                  Continue;
                FCanvas[dy * FInfo.Width + dx] := bg;
              end;
          end;
      end;
    gdmRestorePrevious:
      if Length(FSaveCanvas) = Length(FCanvas) then
        begin
          if Length(FCanvas) > 0 then
            Move(FSaveCanvas[0], FCanvas[0], Length(FCanvas) * SizeOf(TRColor));
        end;
  end;

  FStateIndex := AIndex;
end;

procedure TGIFDecoder.RenderFrame(AIndex: Integer; ADest: TMRaster);
begin
  CheckLoaded;
  CheckIndex(AIndex);
  if ADest = nil then
    raise EGIFError.Create('GIF: destination raster is nil');

  if (FStateIndex < 0) or (AIndex <= FStateIndex) or
    (Length(FCanvas) <> FInfo.Width * FInfo.Height) then
    begin
      InitCanvas;
      FStateIndex := -1;
    end;

  while FStateIndex < AIndex do
    begin
      if FStateIndex + 1 = AIndex then
        ApplyFrame(FStateIndex + 1, ADest)
      else
        ApplyFrame(FStateIndex + 1, nil);
    end;
end;

function TGIFDecoder.RenderFrameRaster(AIndex: Integer): TMRaster;
begin
  Result := TMRaster.Create;
  try
    RenderFrame(AIndex, Result);
  except
    DisposeObject(Result);
    raise;
  end;
end;

end.