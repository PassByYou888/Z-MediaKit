unit MediaKitDemoMedia;

{ Shared synthetic media generator for the Z-MediaKit demo suite.
  Everything is encoded in-process by TContainerEncoder from a sine tone and
  a moving colour pattern, so no external sample files are required. }

{$mode objfpc}{$H+}

interface

uses
  SysUtils, Classes, Math, Z.Core, Z.MemoryRaster,
  MediaKit.Container.Types, MediaKit.Container, MediaKit.Container.Encode;

type
  TSingleArray = array of Single;

function BuildDemoMedia(const AOutFile: string; AFormat: TContainerFormat;
  ACodec, AAudioCodec: TCodecKind;
  AWidth, AHeight, AFrames, AFPS: Integer;
  out AError: string;
  AQParam: Integer = 28): Boolean;

function ReadFileAsBytes(const AFileName: string; out AData: TBytes): Boolean;
function BytesAsString(const AData: TBytes): string;

implementation

function FileSizeOfFile(const AFileName: string): Int64; forward;

procedure FillFrame(Raster: TMRaster; AWidth, AHeight, AIndex: Integer);
var
  x, y, v: Integer;
  r, g, b: Byte;
begin
  Raster.SetSize(AWidth, AHeight, RColor(14, 22, 38));
  for y := 0 to AHeight - 1 do
    for x := 0 to AWidth - 1 do
      begin
        v := (x * 2 + y + AIndex * 9) mod 256;
        r := Byte(32 + ((v + AIndex * 11) mod 180));
        g := Byte(48 + ((x * 3 + AIndex * 15) mod 170));
        b := Byte(80 + ((y * 4 + AIndex * 7) mod 160));
        Raster.DirectPixel[x, y] := RColor(r, g, b);
      end;
end;

function MakeTonePcm(ASampleRate, AChannels, AFrames: Integer): TSingleArray;
var
  i, ch: Integer;
  t, base: Double;
begin
  SetLength(Result, AFrames * AChannels);
  for i := 0 to AFrames - 1 do
    begin
      t := i / ASampleRate;
      base := 0.22 * Sin(2 * Pi * 440 * t) * (0.72 + 0.28 * Sin(2 * Pi * 3 * t));
      for ch := 0 to AChannels - 1 do
        if ch = 0 then
          Result[i * AChannels + ch] := base
        else
          Result[i * AChannels + ch] := base * 0.8;
    end;
end;

function AudioBitrateFor(ACodec: TCodecKind): Integer;
begin
  case ACodec of
    ckMP3: Result := 192;
    ckAAC: Result := 128;
    ckFLAC: Result := 512;
    ckOpus: Result := 96;
  else
    Result := 128;
  end;
end;

function BuildDemoMedia(const AOutFile: string; AFormat: TContainerFormat;
  ACodec, AAudioCodec: TCodecKind;
  AWidth, AHeight, AFrames, AFPS: Integer;
  out AError: string;
  AQParam: Integer): Boolean;
var
  enc: TContainerEncoder;
  vs: TContainerVideoEncodeSettings;
  audSettings: TContainerAudioEncodeSettings;
  raster: TMRaster;
  pcm: TSingleArray;
  sampleRate, channels, pcmFrames, i: Integer;
  haveVideo: Boolean;
begin
  Result := False;
  AError := '';
  enc := nil;
  raster := nil;
  try
    DeleteFile(AOutFile);
    enc := TContainerEncoder.Create(AFormat, AOutFile);
    haveVideo := (ACodec = ckH264) or (ACodec = ckH265);

    if AAudioCodec <> ckUnknown then
      begin
        sampleRate := 44100;
        if AAudioCodec = ckOpus then
          sampleRate := 48000;
        channels := 2;
        pcmFrames := Round(sampleRate * (AFrames / AFPS));
        pcm := MakeTonePcm(sampleRate, channels, pcmFrames);
        audSettings := DefaultContainerAudioEncodeSettings(AAudioCodec, sampleRate,
          channels, AudioBitrateFor(AAudioCodec));
        if not enc.LoadAudio(audSettings, PSingle(@pcm[0]), pcmFrames) then
          begin
            AError := 'LoadAudio failed: ' + enc.LastError;
            Exit;
          end;
      end;

    if haveVideo then
      begin
        vs := DefaultContainerVideoEncodeSettings(ACodec);
        vs.Width := AWidth;
        vs.Height := AHeight;
        vs.FPSNum := AFPS;
        vs.FPSDen := 1;
        vs.QParam := AQParam;
        vs.TotalFrames := AFrames;
        if not enc.OpenVideo(vs) then
          begin
            AError := 'OpenVideo failed: ' + enc.LastError;
            Exit;
          end;
        raster := TMRaster.Create;
        for i := 0 to AFrames - 1 do
          begin
            FillFrame(raster, AWidth, AHeight, i);
            if not enc.AddVideoFrame(raster) then
              begin
                AError := Format('AddVideoFrame(%d) failed: %s', [i, enc.LastError]);
                Exit;
              end;
          end;
      end;

    if not enc.Finish then
      begin
        AError := 'Finish failed: ' + enc.LastError;
        Exit;
      end;
  except
    on E: Exception do
      AError := E.ClassName + ': ' + E.Message;
  end;
  if raster <> nil then
    raster.Free;
  if enc <> nil then
    enc.Free;
  if AError = '' then
    begin
      Result := FileExists(AOutFile) and (FileSizeOfFile(AOutFile) > 0);
      if not Result then
        AError := 'output file missing or empty: ' + AOutFile;
    end;
end;

function FileSizeOfFile(const AFileName: string): Int64;
var
  fs: TFileStream;
begin
  Result := 0;
  if FileExists(AFileName) then
    begin
      fs := TFileStream.Create(AFileName, fmOpenRead or fmShareDenyWrite);
      try
        Result := fs.Size;
      finally
        fs.Free;
      end;
    end;
end;

function ReadFileAsBytes(const AFileName: string; out AData: TBytes): Boolean;
var
  fs: TFileStream;
begin
  Result := False;
  AData := nil;
  if not FileExists(AFileName) then
    Exit;
  fs := TFileStream.Create(AFileName, fmOpenRead or fmShareDenyWrite);
  try
    SetLength(AData, fs.Size);
    if fs.Size > 0 then
      fs.ReadBuffer(AData[0], fs.Size);
    Result := True;
  finally
    fs.Free;
  end;
end;

function BytesAsString(const AData: TBytes): string;
var
  i: Integer;
begin
  SetLength(Result, Length(AData));
  for i := 0 to High(AData) do
    Result[i + 1] := Chr(AData[i]);
end;

end.