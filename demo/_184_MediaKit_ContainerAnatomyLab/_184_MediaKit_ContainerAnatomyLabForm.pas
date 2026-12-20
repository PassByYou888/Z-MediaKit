unit _184_MediaKit_ContainerAnatomyLabForm;

{ Demo 184 - MediaKit Container Anatomy.
  Encodes a short synthetic MP4 (H.264 + MP3) in-process, then opens it with
  TContainerReader and prints track metadata, sample counts, keyframe flags
  and first-sample payload checks. }

{$mode objfpc}{$H+}

interface

uses
  SysUtils, Classes, Forms, Controls,
  MediaKitDemoBase, MediaKitDemoMedia,
  MediaKit.Container.Types, MediaKit.Container;

type
  TContainerAnatomyLabForm = class(TMediaKitDemoForm)
  private
    procedure ActionRunAll(Sender: TObject);
  public
    constructor Create(AOwner: TComponent); override;
    function RunSmoke: Integer; override;
  end;

implementation

constructor TContainerAnatomyLabForm.Create(AOwner: TComponent);
begin
  inherited Create(AOwner);
  SetupDemo('MediaKit Container Anatomy Lab',
    'Open a synthetic MP4 with TContainerReader and inspect track metadata, samples and keyframes',
    'Understand what MediaKit stores per track and per sample without writing a parser by hand.',
    'Click "Run All Checks" to encode the clip, probe it and read samples back (or "-smoke").');
  AddButton('Run All Checks', @ActionRunAll);
end;

procedure TContainerAnatomyLabForm.ActionRunAll(Sender: TObject);
var
  outFile, desc, err: string;
  lines: TStringList;
  ok, foundVideo, foundAudio: Boolean;
  fmt: TContainerFormat;
  rd: TContainerReader;
  i, trackCount, vTrack, aTrack: Integer;
  ti: TContainerTrackInfo;
  si: TContainerSample;
  pData: PByte;
  sz: Int64;
begin
  BeginRun('Container Anatomy Full Check');
  outFile := ExePath('_anatomy.mp4');
  ok := BuildDemoMedia(outFile, cfMP4, ckH264, ckMP3, 128, 96, 15, 15, err);
  Check(ok, 'synthetic MP4 encode', err);
  if not ok then
    begin
      EndRun;
      Exit;
    end;
  LogLine(Format('encoded %s (%d bytes)', [ExtractFileName(outFile), FileSizeOf(outFile)]));

  ok := ContainerDetectFileFormat(outFile, fmt);
  Check(ok and (fmt = cfMP4), 'detect container format', ContainerFormatName(fmt));
  ok := ContainerProbeFile(outFile, desc);
  Check(ok, 'ContainerProbeFile', desc);
  desc := ContainerDescribeFile(outFile);
  lines := TStringList.Create;
  try
    lines.Text := desc;
    for i := 0 to lines.Count - 1 do
      if Trim(lines[i]) <> '' then
        LogLine('  ' + Trim(lines[i]));
  finally
    lines.Free;
  end;
  Check(Length(desc) > 0, 'ContainerDescribeFile non-empty', IntToStr(Length(desc)) + ' chars');

  rd := TContainerReader.Create;
  try
    ok := rd.OpenFile(outFile);
    Check(ok, 'reader.OpenFile', rd.LastError);
    if not ok then
      begin
        EndRun;
        Exit;
      end;
    trackCount := rd.TrackCount;
    Check(trackCount = 2, 'track count', IntToStr(trackCount));
    foundVideo := False;
    foundAudio := False;
    vTrack := -1;
    aTrack := -1;
    for i := 0 to trackCount - 1 do
      begin
        ti := rd.TrackInfo(i);
        if ti.Kind = tkVideo then
          begin
            foundVideo := True;
            vTrack := i;
            LogLine(Format('VIDEO track[%d] codec=%s %dx%d fps=30/%d samples=%d keys=%d timescale=%d duration=%d',
              [i, ti.CodecName, ti.Width, ti.Height, 1, rd.SampleCount(i),
               ti.KeyFrameCount, ti.Timescale, ti.Duration]));
            Check((ti.Codec = ckH264) and (ti.Width = 128) and (ti.Height = 96),
              'video track metadata', Format('%dx%d %s', [ti.Width, ti.Height, ti.CodecName]));
            Check(rd.SampleCount(i) = 15, 'video sample count', IntToStr(rd.SampleCount(i)));
            Check(ti.KeyFrameCount >= 1, 'video keyframes >= 1', IntToStr(ti.KeyFrameCount));
          end
        else
          begin
            foundAudio := True;
            aTrack := i;
            LogLine(Format('AUDIO track[%d] codec=%s %d Hz %d ch bitrate=%d samples=%d keys=%d timescale=%d duration=%d',
              [i, ti.CodecName, ti.SampleRate, ti.Channels, ti.Bitrate,
               rd.SampleCount(i), ti.KeyFrameCount, ti.Timescale, ti.Duration]));
            Check((ti.Codec = ckMP3) and (ti.SampleRate = 44100) and (ti.Channels = 2),
              'audio track metadata', Format('%s %d Hz %d ch', [ti.CodecName, ti.SampleRate, ti.Channels]));
            Check(rd.SampleCount(i) > 0, 'audio sample count > 0', IntToStr(rd.SampleCount(i)));
          end;
      end;
    Check(foundVideo and foundAudio, 'both tracks present', 'video + audio');

    if vTrack >= 0 then
      begin
        LogLine('First 4 video samples (pts / duration / key / size):');
        for i := 0 to 3 do
          if i < rd.SampleCount(vTrack) then
            begin
              si := rd.SampleInfo(vTrack, i);
              LogLine(Format('  #%d pts=%d dur=%d key=%s size=%d',
                [i, si.PTS, si.Duration, BoolToStr(si.IsKey, True), si.Size]));
            end;
        si := rd.SampleInfo(vTrack, 0);
        Check(si.IsKey, 'first video sample is keyframe', BoolToStr(si.IsKey, True));
        ok := rd.ReadSample(vTrack, 0, pData, sz);
        Check(ok and (sz = si.Size) and (sz > 0), 'read first video sample',
          Format('size=%d expected=%d', [sz, si.Size]));
        si := rd.SampleInfo(vTrack, 0);
        ok := rd.ReadSample(vTrack, 0, pData, sz);
        if ok and (sz >= 4) then
          LogLine(Format('  first 4 payload bytes: %02x %02x %02x %02x',
            [pData[0], pData[1], pData[2], pData[3]]));
      end;
    if aTrack >= 0 then
      begin
        si := rd.SampleInfo(aTrack, 0);
        ok := rd.ReadSample(aTrack, 0, pData, sz);
        Check(ok and (sz = si.Size) and (sz > 0), 'read first audio sample',
          Format('size=%d expected=%d', [sz, si.Size]));
      end;
  finally
    rd.Free;
  end;
  EndRun;
end;

function TContainerAnatomyLabForm.RunSmoke: Integer;
begin
  ActionRunAll(nil);
  if FailCount = 0 then
    Result := 0
  else
    Result := 1;
end;

end.