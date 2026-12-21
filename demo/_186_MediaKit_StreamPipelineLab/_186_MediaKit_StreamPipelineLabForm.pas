unit _186_MediaKit_StreamPipelineLabForm;

{ Demo 186 - MediaKit Stream Pipeline.
  Treats a container as a live sample feed: TContainerFileSource reads an
  MKV (H.265 + AAC) into TStreamSample records and TContainerStreamSink writes
  the same sequence into a new MP4 without touching codec internals. }

{$mode objfpc}{$H+}

interface

uses
  SysUtils, Classes, Forms, Controls,
  MediaKitDemoBase, MediaKitDemoMedia,
  MediaKit.Container.Types, MediaKit.Container, MediaKit.Stream;

type
  TStreamPipelineLabForm = class(TMediaKitDemoForm)
  private
    procedure ActionRunAll(Sender: TObject);
  public
    constructor Create(AOwner: TComponent); override;
    function RunSmoke: Integer; override;
  end;

implementation

constructor TStreamPipelineLabForm.Create(AOwner: TComponent);
begin
  inherited Create(AOwner);
  SetupDemo('MediaKit Stream Pipeline Lab',
    'TContainerFileSource -> TStreamSample loop -> TContainerStreamSink (MKV in, MP4 out)',
    'Demonstrate the live-style sample pump shared by RTSP/RTMP without any network involved.',
    'Click "Run All Checks" to encode an MKV, pump every sample into an MP4 and verify both files (or "-smoke").');
  AddButton('Run All Checks', @ActionRunAll);
end;

procedure TStreamPipelineLabForm.ActionRunAll(Sender: TObject);
var
  src, dst, err, desc, infoText, addErr: string;
  srcOk, ok: Boolean;
  source: TContainerFileSource;
  sink: TContainerStreamSink;
  sample: TStreamSample;
  rd: TContainerReader;
  total, vCount, aCount, payloadBytes, i, tc: Integer;
  firstSample: Boolean;
  ti: TContainerTrackInfo;
begin
  BeginRun('Stream Pipeline Full Check');
  src := ExePath('_pipe_src.mkv');
  dst := ExePath('_pipe_out.mp4');

  srcOk := BuildDemoMedia(src, cfMKV, ckH265, ckAAC, 128, 96, 15, 15, err);
  Check(srcOk, 'synthetic MKV encode (H.265 + AAC)', err);
  if not srcOk then
    begin
      EndRun;
      Exit;
    end;
  LogLine(Format('source MKV: %d bytes', [FileSizeOf(src)]));

  source := TContainerFileSource.Create;
  sink := TContainerStreamSink.Create(cfMP4, dst);
  try
    ok := source.Open(src, err);
    Check(ok, 'file source Open', err);
    if not ok then
      begin
        EndRun;
        Exit;
      end;
    LogLine(Format('source samples: video=%d audio=%d', [source.VideoSampleCount, source.AudioSampleCount]));
    LogLine('media info: ' + StreamDescribeMediaInfo(source.Info));
    Check(source.Info.HasVideo and (source.Info.VideoCodec = ckH265) and
      (source.Info.Width = 128) and (source.Info.Height = 96),
      'source video info', Format('%s %dx%d', [CodecKindName(source.Info.VideoCodec),
      source.Info.Width, source.Info.Height]));
    Check(source.Info.HasAudio and (source.Info.AudioCodec = ckAAC) and
      (source.Info.SampleRate = 44100) and (source.Info.Channels = 2),
      'source audio info', Format('%s %d Hz %d ch', [CodecKindName(source.Info.AudioCodec),
      source.Info.SampleRate, source.Info.Channels]));

    ok := sink.Open(source.Info);
    Check(ok, 'stream sink Open', sink.LastError);
    if not ok then
      begin
        EndRun;
        Exit;
      end;

    total := 0; vCount := 0; aCount := 0; payloadBytes := 0; addErr := '';
    while source.NextSample(sample) do
      begin
        Inc(total);
        Inc(payloadBytes, Length(sample.Data));
        if sample.Kind = tkVideo then Inc(vCount) else Inc(aCount);
        if not sink.AddSample(sample) then
          begin
            addErr := sink.LastError;
            Break;
          end;
      end;
    Check(addErr = '', 'pump all samples', addErr);
    LogLine(Format('pumped samples=%d video=%d audio=%d payload=%d bytes',
      [total, vCount, aCount, payloadBytes]));
    Check(total = source.VideoSampleCount + source.AudioSampleCount, 'all source samples pumped',
      IntToStr(total));
    Check(vCount = source.VideoSampleCount, 'video sample count preserved', IntToStr(vCount));
    Check(aCount = source.AudioSampleCount, 'audio sample count preserved', IntToStr(aCount));
    Check(payloadBytes > 0, 'payload bytes > 0', IntToStr(payloadBytes));

    ok := sink.Finish;
    Check(ok, 'stream sink Finish', sink.LastError);
    LogLine(Format('sink counters: video=%d audio=%d', [sink.VideoSamples, sink.AudioSamples]));
    // Release the sink (and its output stream) before probing the file.
    sink.Free;
    sink := nil;
    Check(FileExists(dst) and (FileSizeOf(dst) > 0), 'MP4 written', IntToStr(FileSizeOf(dst)) + ' bytes');

    ok := source.Rewind;
    Check(ok, 'source Rewind', BoolToStr(ok, True));
    firstSample := source.NextSample(sample);
    Check(firstSample and (Length(sample.Data) > 0), 'read after Rewind', IntToStr(Length(sample.Data)) + ' bytes');

    ok := ContainerProbeFile(dst, desc);
    Check(ok, 'probe pumped MP4', desc);

    rd := TContainerReader.Create;
    try
      ok := rd.OpenFile(dst);
      Check(ok, 'reader opens pumped MP4', rd.LastError);
      if ok then
        begin
          tc := rd.TrackCount;
          Check(tc = 2, 'pumped MP4 track count', IntToStr(tc));
          for i := 0 to tc - 1 do
            begin
              ti := rd.TrackInfo(i);
              LogLine(Format('  out track[%d] %s samples=%d', [i, ti.CodecName, rd.SampleCount(i)]));
            end;
          if tc >= 2 then
            begin
              Check(rd.SampleCount(0) = vCount, 'MP4 video samples match', IntToStr(rd.SampleCount(0)));
              Check(rd.SampleCount(1) = aCount, 'MP4 audio samples match', IntToStr(rd.SampleCount(1)));
            end;
        end;
    finally
      rd.Free;
    end;
  finally
    sink.Free;
    source.Free;
  end;
  EndRun;
end;

function TStreamPipelineLabForm.RunSmoke: Integer;
begin
  try
    ActionRunAll(nil);
    if FailCount = 0 then
      Result := 0
    else
      Result := 1;
  except
    on E: Exception do
      begin
        LogLine('EXCEPTION: ' + E.ClassName + ': ' + E.Message);
        SaveOutputs;
        Result := 2;
      end;
  end;
end;

end.