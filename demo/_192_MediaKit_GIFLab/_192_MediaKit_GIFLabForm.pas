unit _192_MediaKit_GIFLabForm;

{ Demo 192 - MediaKit GIF Lab.

  Exercises the pure-Pascal GIF87a/GIF89a codec folded into Z-MediaKit:
  builds a self-contained synthetic clip, writes an animated GIF and a
  still GIF through the MediaKit.GIF facade, decodes every frame back,
  compares pixels with the source, and checks the FormatCenter and
  Container.Types GIF registration (mffGIF / ckGIF). }

{$mode objfpc}{$H+}

interface

uses
  SysUtils, Classes, Forms, Controls, Math,
  MediaKitDemoBase, MediaKit.Container.Types, MediaKit.FormatCenter,
  Z.Core, Z.MemoryRaster, Z.Agg.Color32,
  MediaKit.GIF.Types, MediaKit.GIF;

type
  TGIFLabForm = class(TMediaKitDemoForm)
  private
    FPreview: TMRaster;
    procedure ActionRunAll(Sender: TObject);
  public
    constructor Create(AOwner: TComponent); override;
    destructor Destroy; override;
    function RunSmoke: Integer; override;
  end;

const
  ClipFrames = 6;
  ClipW = 128;
  ClipH = 96;

implementation

function NewRaster(W, H: Integer): TMRaster;
begin
  Result := TMRaster.Create;
  Result.SetSize(W, H);
end;

procedure FillPixels(R: TMRaster; AX, AY, AW, AH: Integer; C: TRColor);
var
  x, y, x2, y2: Integer;
  row: PRColorArray;
begin
  x2 := Min(R.Width, AX + AW) - 1;
  y2 := Min(R.Height, AY + AH) - 1;
  for y := Max(0, AY) to y2 do
    begin
      row := R.ScanLine[y];
      for x := Max(0, AX) to x2 do
        row^[x] := C;
    end;
end;

function MakeClipFrame(W, H, AIndex, ACount: Integer): TMRaster;
var
  x, y, ballX, ballY, barW: Integer;
  row: PRColorArray;
  accent: TRColor;
begin
  Result := NewRaster(W, H);
  for y := 0 to H - 1 do
    begin
      row := Result.ScanLine[y];
      for x := 0 to W - 1 do
        row^[x] := RColor(10, 18, 22, 255);
    end;
  { Static panel and grid: unchanged between frames. }
  FillPixels(Result, 8, 24, W - 16, H - 32, RColor(30, 36, 54, 255));
  for y := 24 to H - 9 do
    if (y mod 16) = 0 then
      FillPixels(Result, 8, y, W - 16, 1, RColor(36, 44, 64, 255));
  for x := 8 to W - 9 do
    if (x mod 16) = 0 then
      FillPixels(Result, x, 24, 1, H - 32, RColor(36, 44, 64, 255));
  case AIndex mod 4 of
    0: accent := RColor(240, 200, 60, 255);
    1: accent := RColor(60, 200, 240, 255);
    2: accent := RColor(104, 224, 104, 255);
  else
    accent := RColor(240, 120, 120, 255);
  end;
  { Cycling accent block in the header. }
  FillPixels(Result, 12, 6, 44, 10, accent);
  { Moving ball. }
  ballX := 22 + (AIndex * (W - 44)) div Max(1, ACount - 1);
  ballY := H div 2;
  for y := 0 to H - 1 do
    begin
      row := Result.ScanLine[y];
      for x := 0 to W - 1 do
        if Sqr(x - ballX) + Sqr(y - ballY) <= 81 then
          row^[x] := accent;
    end;
  { Growing progress bar. }
  barW := ((AIndex + 1) * (W - 32)) div ACount;
  FillPixels(Result, 16, H - 14, W - 32, 6, RColor(40, 52, 72, 255));
  FillPixels(Result, 16, H - 14, barW, 6, RColor(80, 208, 96, 255));
end;

function DiffPixels(A, B: TMRaster): Integer;
var
  x, y: Integer;
  ra, rb: PRColorArray;
begin
  Result := 0;
  if (A.Width <> B.Width) or (A.Height <> B.Height) then
    Exit(MaxInt);
  for y := 0 to A.Height - 1 do
    begin
      ra := A.ScanLine[y];
      rb := B.ScanLine[y];
      for x := 0 to A.Width - 1 do
        if (ra^[x] and $00FFFFFF) <> (rb^[x] and $00FFFFFF) then
          Inc(Result);
    end;
end;

function ReadHeader(const AFileName: string; AMax: Integer): TBytes;
var
  fs: TFileStream;
  n: Integer;
begin
  SetLength(Result, 0);
  fs := TFileStream.Create(AFileName, fmOpenRead or fmShareDenyWrite);
  try
    n := Min(AMax, fs.Size);
    SetLength(Result, n);
    if n > 0 then
      fs.ReadBuffer(Result[0], n);
  finally
    fs.Free;
  end;
end;

constructor TGIFLabForm.Create(AOwner: TComponent);
begin
  inherited Create(AOwner);
  FPreview := nil;
  SetupDemo('MediaKit GIF Lab',
    'Pure Pascal GIF87a/GIF89a encode/decode with palette quantisation, delta animation and FormatCenter registration',
    'Encode a built-in 6-frame clip through the MediaKit.GIF facade, decode every frame back and verify mffGIF / ckGIF integration.',
    'Click "Run All Checks" to run the full GIF pipeline check (or launch with "-smoke").');
  EnablePreview('Animated GIF decoded frame 0');
  AddButton('Run All Checks', @ActionRunAll);
end;

destructor TGIFLabForm.Destroy;
begin
  if FPreview <> nil then
    DisposeObject(FPreview);
  inherited Destroy;
end;

procedure TGIFLabForm.ActionRunAll(Sender: TObject);
var
  frames, decoded: TRasterArray;
  i, diffs: Integer;
  animFile, stillFile: string;
  info: TGIFInfo;
  single: TGIFInfo;
  fmt: TMediaFileFormatInfo;
  header: TBytes;
  ok: Boolean;
  srcSize: Int64;
begin
  BeginRun('GIF facade encode, decode round-trip and FormatCenter registration');
  animFile := ExePath('_192_anim.gif');
  stillFile := ExePath('_192_still.gif');
  SetLength(frames, ClipFrames);
  for i := 0 to ClipFrames - 1 do
    frames[i] := MakeClipFrame(ClipW, ClipH, i, ClipFrames);
  if FPreview = nil then
    begin
      FPreview := MakeClipFrame(ClipW, ClipH, 0, ClipFrames);
      SetPreviewRaster(FPreview);
    end;
  try
    srcSize := RastersToGIFFile(animFile, frames, 10, 0, False);
    Check((srcSize > 0) and FileExists(animFile), 'animated GIF written', IntToStr(srcSize) + ' bytes');
    Check(GIFIsGIFFile(animFile), 'GIFIsGIFFile', animFile);
    info := GIFInfoFromFile(animFile);
    Check(info.Version = gvGIF89a, 'animated file is GIF89a', GIFVersionName(info.Version));
    Check((info.Width = ClipW) and (info.Height = ClipH), 'logical screen size', Format('%dx%d', [info.Width, info.Height]));
    Check(info.FrameCount = ClipFrames, 'frame count', IntToStr(info.FrameCount));
    Check(info.TotalDelayCs = ClipFrames * 10, 'total delay', IntToStr(info.TotalDelayCs));

    decoded := GIFFileToRasters(animFile);
    try
      Check(Length(decoded) = ClipFrames, 'decoded frame count', IntToStr(Length(decoded)));
      ok := Length(decoded) = ClipFrames;
      for i := 0 to High(decoded) do
        if i < ClipFrames then
          begin
            diffs := DiffPixels(frames[i], decoded[i]);
            if diffs <> 0 then
              ok := False;
            Check(diffs = 0, Format('frame %d pixel exact', [i]), Format('diff=%d', [diffs]));
          end;
      Check(ok, 'all frames round-trip losslessly', '');
    finally
      for i := 0 to High(decoded) do
        if decoded[i] <> nil then
          DisposeObject(decoded[i]);
    end;

    RasterToGIFFile(stillFile, frames[0], False);
    single := GIFInfoFromFile(stillFile);
    Check((single.FrameCount = 1) and (single.Width = ClipW), 'still GIF written', Format('frames=%d %dx%d', [single.FrameCount, single.Width, single.Height]));

    header := ReadHeader(animFile, 64);
    Check(FormatCenterDetect(header) = mffGIF, 'FormatCenterDetect -> mffGIF', FormatCenterName(FormatCenterDetect(header)));
    Check(FormatCenterFindByExtension('.gif') = mffGIF, 'FormatCenterFindByExtension(.gif)', FormatCenterName(FormatCenterFindByExtension('photo.gif')));
    Check(FormatCenterFindByMime('image/gif') = mffGIF, 'FormatCenterFindByMime(image/gif)', '');
    fmt := FormatCenterInfo(mffGIF);
    Check(fmt.Codec = ckGIF, 'mffGIF codec = ckGIF', CodecKindName(fmt.Codec));
    Check(FormatCenterSupportsCodec(mffGIF, ckGIF), 'FormatCenterSupportsCodec(mffGIF, ckGIF)', '');
    Check(CodecKindFromCodecID('V_GIF') = ckGIF, 'CodecKindFromCodecID(V_GIF)', CodecKindName(CodecKindFromCodecID('V_GIF')));
    Check(IsSupportedVideoCodec(ckGIF), 'IsSupportedVideoCodec(ckGIF)', '');
    Check(Pos('.gif', FormatCenterCodecExtensions(ckGIF)) > 0, 'FormatCenterCodecExtensions(ckGIF)', FormatCenterCodecExtensions(ckGIF));
    LogLine(Format('GIF info: version=%s canvas=%dx%d frames=%d totalDelayCs=%d file=%d bytes',
      [GIFVersionName(info.Version), info.Width, info.Height, info.FrameCount, info.TotalDelayCs, srcSize]));
  finally
    for i := 0 to High(frames) do
      if frames[i] <> nil then
        DisposeObject(frames[i]);
  end;
  EndRun;
end;

function TGIFLabForm.RunSmoke: Integer;
begin
  ActionRunAll(nil);
  if FailCount = 0 then
    Result := 0
  else
    Result := 1;
end;

end.