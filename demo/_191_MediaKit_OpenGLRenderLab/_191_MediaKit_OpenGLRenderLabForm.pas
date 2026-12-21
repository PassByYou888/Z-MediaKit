unit _191_MediaKit_OpenGLRenderLabForm;

{ Demo 191 - MediaKit OpenGL Render + FFmpeg Encode Lab.
  Renders fifteen animated frames through the Lazarus/LCL OpenGL presenter
  (Z.DrawEngine.LCL.OpenGL / TDrawEngine_OpenGL), captures each frame from the
  GL framebuffer, encodes the captured BGRA frames with FFmpeg 9.0.2 libx264
  through MediaKit.FFmpeg, muxes the elementary stream into MP4 with MediaKit,
  then decodes the MP4 back through FFmpeg and checks the frame count. }

{$MODE DELPHI}{$H+}

interface

uses
  SysUtils, Classes, Forms, Controls, ExtCtrls, Math,
  Z.Core, Z.PascalStrings, Z.Status, Z.MemoryRaster, Z.Geometry2D, Z.DrawEngine,
  Z.DrawEngine.LCL.OpenGL,
  MediaKitDemoBase, MediaKit.Container.Types, MediaKit.Container, MediaKit.FFmpeg;

type
  TOpenGLRenderLabForm = class(TMediaKitDemoForm)
  private
    FGL: TDrawEngine_OpenGL;
    FHost: TPanel;
    FScene: TMRaster;
    FCapture: TMRaster;
    FFrameIndex: Integer;
    procedure BuildScene(AIndex: Integer);
    procedure RenderScene(Sender: TObject);
    function CaptureGL(AOut: TMRaster): Boolean;
    function FrameHasContent(ARaster: TMRaster): Boolean;
    procedure ActionRunAll(Sender: TObject);
  public
    constructor Create(AOwner: TComponent); override;
    destructor Destroy; override;
    function RunSmoke: Integer; override;
  end;

implementation

constructor TOpenGLRenderLabForm.Create(AOwner: TComponent);
begin
  inherited Create(AOwner);
  SetupDemo('MediaKit OpenGL Render + FFmpeg Encode Lab',
    'OpenGL presenter -> TMRaster capture -> FFmpeg libx264 -> MediaKit MP4 -> FFmpeg decode',
    'Show the render path: a raster scene drawn in OpenGL, captured from the GL buffer, encoded by FFmpeg, wrapped into MP4 by MediaKit.',
    'The right pane is a live OpenGL preview. Click "Run All Checks" to render 15 frames, encode, probe and decode them (or use "-smoke").');
  FHost := EnablePreview('OpenGL preview - TDrawEngine_OpenGL', 520);
  FScene := TMRaster.Create;
  FCapture := TMRaster.Create;
  SetPreviewRaster(FCapture);
  FFrameIndex := 0;

  FGL := TDrawEngine_OpenGL.Create(Self);
  FGL.Parent := FHost;
  FGL.Align := alClient;
  FGL.SetDesignSize(520, 340);
  FGL.ClearColor := DEColor(0.03, 0.05, 0.09, 1);
  FGL.AutoClear := True;
  FGL.OnRender := RenderScene;

  AddButton('Run All Checks', ActionRunAll);
  BuildScene(0);
end;

destructor TOpenGLRenderLabForm.Destroy;
begin
  if FScene <> nil then
    FScene.Free;
  if FCapture <> nil then
    FCapture.Free;
  inherited Destroy;
end;

procedure TOpenGLRenderLabForm.BuildScene(AIndex: Integer);
var
  x, y, w, h: Integer;
  t, r, g, b: Integer;
begin
  w := 480;
  h := 270;
  FScene.SetSize(w, h, RColor(8, 12, 22));
  for y := 0 to h - 1 do
    for x := 0 to w - 1 do
      begin
        t := (x * 3 + y * 2 + AIndex * 18) mod 360;
        r := 24 + ((t * 160) div 360);
        g := 36 + (((t + 90) mod 360) * 150) div 360;
        b := 70 + (((t + 180) mod 360) * 150) div 360;
        FScene.DirectPixel[x, y] := RColor(r, g, b);
      end;
  { Moving light bar and vertical marker make each frame visibly different. }
  for y := 40 to 190 do
    for x := 0 to 47 do
      if (22 + AIndex * 29 + x) < w then
        FScene.DirectPixel[22 + AIndex * 29 + x, y] := RColor(255, 214, 92);
  for y := 200 to 225 do
    for x := 16 to w - 17 do
      if ((x + AIndex * 7) mod 40) < 22 then
        FScene.DirectPixel[x, y] := RColor(230, 240, 255);
end;

procedure TOpenGLRenderLabForm.RenderScene(Sender: TObject);
begin
  FGL.Engine.FillBox(RectV2(0, 0, 520, 340), DEColor(0.03, 0.05, 0.09, 1));
  { Caption bar and the scene raster as a GL texture. }
  FGL.Engine.FillBox(RectV2(0, 0, 520, 30), DEColor(0.07, 0.15, 0.25, 1));
  FGL.Engine.DrawPicture(FScene, RectV2(0, 0, 480, 270), RectV2(20, 24, 500, 294), 1);
  FGL.Engine.DrawText('OpenGL + FFmpeg 9.0.2', 16,
    RectV2(12, 4, 508, 28), DEColor(1, 0.94, 0.72, 1), False);
  FGL.Engine.DrawText('Rendered frame ' + IntToStr(FFrameIndex) +
    ' / 15  -  GL capture', 15,
    RectV2(20, 302, 500, 332), DEColor(0.9, 0.95, 1, 1), False);
end;

function TOpenGLRenderLabForm.CaptureGL(AOut: TMRaster): Boolean;
var
  I: Integer;
begin
  Result := False;
  if (FGL = nil) or (not FGL.HandleAllocated) or (AOut = nil) then
    Exit;
  try
    for I := 1 to 2 do
      begin
        FGL.InvalidateGL;
        Application.ProcessMessages;
      end;
    FGL.RenderAndPresent;
    Application.ProcessMessages;
    Result := FGL.CaptureToRaster(AOut, True);
  except
    Result := False;
  end;
end;

function TOpenGLRenderLabForm.FrameHasContent(ARaster: TMRaster): Boolean;
var
  x, y, bright: Integer;
  c: TRColor;
begin
  Result := False;
  if (ARaster = nil) or (ARaster.Width <= 0) or (ARaster.Height <= 0) then
    Exit;
  bright := 0;
  for y := 0 to ARaster.Height - 1 do
    for x := 0 to ARaster.Width - 1 do
      begin
        c := ARaster.DirectPixel[x, y];
        if (Integer(c and $FF) + Integer((c shr 8) and $FF) +
          Integer((c shr 16) and $FF)) > 90 then
          Inc(bright);
      end;
  Result := bright > 500;
end;

procedure TOpenGLRenderLabForm.ActionRunAll(Sender: TObject);
var
  err, desc, outMp4: string;
  ok, capturedAll: Boolean;
  enc: TMediaKitFFmpegEncoder;
  dec: TMediaKitFFmpegDecoder;
  rd: TContainerReader;
  i, decoded: Integer;
  decodedRaster: TMRaster;
begin
  BeginRun('OpenGL Render -> FFmpeg Encode -> MediaKit MP4 -> FFmpeg Decode');

  err := '';
  ok := MediaKitFFmpegLoad('', err);
  Check(ok, 'FFmpeg 9.0.2 libraries load', err);
  if not ok then
    begin
      EndRun;
      Exit;
    end;
  LogLine('FFmpeg version: ' + MediaKitFFmpegVersion);
  LogLine('FFmpeg library dir: ' + MediaKitFFmpegLibraryDir);
  Check(Pos('9.0.2', MediaKitFFmpegVersion) > 0, 'FFmpeg version reports 9.0.2',
    MediaKitFFmpegVersion);
  Check(MediaKitFFmpegMissingCount = 0, 'no missing binding symbols',
    IntToStr(MediaKitFFmpegMissingCount) + ' missing');

  Check((FGL <> nil) and FGL.HandleAllocated, 'LCL OpenGL control allocated',
    'TDrawEngine_OpenGL');
  if (FGL = nil) or (not FGL.HandleAllocated) then
    begin
      EndRun;
      Exit;
    end;

  outMp4 := ExePath('_gl_ffmpeg.mp4');
  DeleteFile(outMp4);
  FFrameIndex := 0;
  BuildScene(0);
  capturedAll := False;
  try
    ok := CaptureGL(FCapture);
    Check(ok and (FCapture.Width > 0) and (FCapture.Height > 0),
      'first GL frame captured', Format('%dx%d', [FCapture.Width, FCapture.Height]));
    if ok then
      FCapture.SaveToFile(ExePath('_gl_frame0.png'));
    Check(FrameHasContent(FCapture), 'GL frame contains rendered pixels',
      Format('%dx%d', [FCapture.Width, FCapture.Height]));
    LogLine(Format('GL backend: max texture=%d, draw calls=%d, glyphs=%d, errors=%d',
      [FGL.GLInterface.MaxTexture, FGL.GLInterface.DrawCallCount,
       FGL.GLInterface.GlyphCount, FGL.GLInterface.GLErrorCount]));
    Check(FGL.GLInterface.MaxTexture > 0, 'OpenGL context reports a texture limit',
      IntToStr(FGL.GLInterface.MaxTexture));

    enc := TMediaKitFFmpegEncoder.Create;
    try
      ok := enc.Open('libx264', FCapture.Width, FCapture.Height, 15, 1200000);
      Check(ok, 'FFmpeg libx264 encoder open', enc.LastError);
      if not ok then
        begin
          EndRun;
          Exit;
        end;

      capturedAll := True;
      for i := 0 to 14 do
        begin
          FFrameIndex := i;
          BuildScene(i);
          if not CaptureGL(FCapture) then
            capturedAll := False;
          if not enc.AddFrame(FCapture) then
            begin
              capturedAll := False;
              LogLine('AddFrame failed at ' + IntToStr(i) + ': ' + enc.LastError);
            end;
        end;
      Check(capturedAll, '15 GL frames rendered, captured and accepted by FFmpeg',
        Format('%dx%d @15fps, encoded=%d', [FCapture.Width, FCapture.Height,
          enc.EncodedFrames]));
      Check(enc.EncodedFrames = 15, 'FFmpeg reports 15 encoded frames',
        IntToStr(enc.EncodedFrames));
      ok := enc.SaveMp4(outMp4, err);
      Check(ok, 'FFmpeg H.264 stream muxed to MP4 by MediaKit', err);
      Check(FileSizeOf(outMp4) > 1000, 'MP4 output written',
        IntToStr(FileSizeOf(outMp4)) + ' bytes');
    finally
      enc.Free;
    end;

    if not FileExists(outMp4) then
      begin
        EndRun;
        Exit;
      end;

    desc := '';
    ok := ContainerProbeFile(outMp4, desc);
    Check(ok, 'MediaKit probes the FFmpeg-encoded MP4', desc);
    rd := TContainerReader.Create;
    try
      ok := rd.OpenFile(outMp4);
      if ok and (rd.TrackCount = 1) then
        ok := (rd.TrackInfo(0).Codec = ckH264) and (rd.SampleCount(0) = 15)
      else
        ok := False;
      Check(ok, 'MediaKit reader sees one H.264 track with 15 samples',
        Format('tracks=%d samples=%d', [rd.TrackCount,
          rd.SampleCount(0)]));
    finally
      rd.Free;
    end;

    dec := TMediaKitFFmpegDecoder.Create;
    decodedRaster := TMRaster.Create;
    try
      ok := dec.Open(outMp4);
      Check(ok, 'FFmpeg decoder opens the MP4', dec.LastError);
      decoded := 0;
      if ok then
        while dec.ReadFrame(decodedRaster) do
          Inc(decoded);
      Check(decoded = 15, 'FFmpeg decodes all 15 frames back to TMRaster',
        Format('decoded=%d, psf=%.1f, total=%.2fs', [decoded, dec.FrameRate,
          dec.TotalSeconds]));
      Check((decodedRaster.Width = FCapture.Width) and
        (decodedRaster.Height = FCapture.Height) and FrameHasContent(decodedRaster),
        'decoded frame matches geometry and has picture content',
        Format('%dx%d', [decodedRaster.Width, decodedRaster.Height]));
    finally
      decodedRaster.Free;
      dec.Free;
    end;
  except
    on E: Exception do
      begin
        LogLine('EXCEPTION: ' + E.ClassName + ': ' + E.Message);
        Check(False, 'render/encode pipeline', E.ClassName + ': ' + E.Message);
      end;
  end;

  FFrameIndex := 0;
  BuildScene(0);
  FGL.InvalidateGL;
  Application.ProcessMessages;
  CaptureGL(FCapture);
  EndRun;
end;

function TOpenGLRenderLabForm.RunSmoke: Integer;
begin
  ActionRunAll(nil);
  if FailCount = 0 then
    Result := 0
  else
    Result := 1;
end;

end.