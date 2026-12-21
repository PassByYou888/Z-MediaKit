unit _189_MediaKit_BitstreamStatsLabForm;

{ Demo 189 - MediaKit Bitstream Statistics.
  Encodes an MP4 (H.264 + AAC), reads every video sample back and walks its
  length-prefixed NAL units with MediaKit.Stream to report frame/NAL size
  statistics and H.264 NAL-type histograms. }

{$mode objfpc}{$H+}

interface

uses
  SysUtils, Classes, Math, Forms, Controls,
  MediaKitDemoBase, MediaKitDemoMedia,
  MediaKit.Container.Types, MediaKit.Container, MediaKit.Stream;

type
  TBitstreamStatsLabForm = class(TMediaKitDemoForm)
  private
    procedure ActionRunAll(Sender: TObject);
  public
    constructor Create(AOwner: TComponent); override;
    function RunSmoke: Integer; override;
  end;

implementation

constructor TBitstreamStatsLabForm.Create(AOwner: TComponent);
begin
  inherited Create(AOwner);
  SetupDemo('MediaKit Bitstream Statistics Lab',
    'Walk length-prefixed H.264 access units and report NAL types, frame sizes and keyframe layout',
    'Inspect what the container layer actually stores per video sample using MediaKit.Stream helpers.',
    'Click "Run All Checks" to encode an MP4 and analyse every video sample (or "-smoke").');
  AddButton('Run All Checks', @ActionRunAll);
end;

procedure TBitstreamStatsLabForm.ActionRunAll(Sender: TObject);
var
  src, err: string;
  ok, allSplit: Boolean;
  rd: TContainerReader;
  i, j, vTrack, sampleCount, nalTotal, nSps, nPps, nIdr, nSlice, nOther: Integer;
  totalBytes, minSize, maxSize, sz: Int64;
  ti: TContainerTrackInfo;
  si: TContainerSample;
  pData: PByte;
  data: TBytes;
  nals: TBytesArray;
  nt: Integer;
  avg: Double;
begin
  BeginRun('Bitstream Statistics Full Check');
  src := ExePath('_stats.mp4');
  ok := BuildDemoMedia(src, cfMP4, ckH264, ckAAC, 128, 96, 15, 15, err);
  Check(ok, 'synthetic MP4 encode (H.264 + AAC)', err);
  if not ok then
    begin
      EndRun;
      Exit;
    end;
  LogLine(Format('file: %s (%d bytes)', [ExtractFileName(src), FileSizeOf(src)]));

  rd := TContainerReader.Create;
  try
    ok := rd.OpenFile(src);
    Check(ok, 'reader open', rd.LastError);
    if not ok then
      begin
        EndRun;
        Exit;
      end;
    vTrack := -1;
    for i := 0 to rd.TrackCount - 1 do
      begin
        ti := rd.TrackInfo(i);
        if ti.Kind = tkVideo then
          vTrack := i
        else
          LogLine(Format('audio track[%d] %s samples=%d', [i, ti.CodecName, rd.SampleCount(i)]));
      end;
    Check(vTrack >= 0, 'video track found', 'index ' + IntToStr(vTrack));
    if vTrack < 0 then
      begin
        EndRun;
        Exit;
      end;
    ti := rd.TrackInfo(vTrack);
    LogLine(Format('video track: %s %dx%d samples=%d keyframes=%d codecPrivate=%d bytes',
      [ti.CodecName, ti.Width, ti.Height, rd.SampleCount(vTrack),
       ti.KeyFrameCount, Length(ti.CodecPrivate)]));
    Check(Length(ti.CodecPrivate) > 0, 'avcC codec private present',
      IntToStr(Length(ti.CodecPrivate)) + ' bytes');
    Check(StreamNALLengthSizeOf(ckH264, ti.CodecPrivate) = 4,
      'NAL length size from avcC', IntToStr(StreamNALLengthSizeOf(ckH264, ti.CodecPrivate)));

    sampleCount := rd.SampleCount(vTrack);
    Check(sampleCount = 15, 'video sample count', IntToStr(sampleCount));
    totalBytes := 0; minSize := High(Int64); maxSize := 0;
    nalTotal := 0; nSps := 0; nPps := 0; nIdr := 0; nSlice := 0; nOther := 0;
    allSplit := True;

    LogLine('sample rows (idx pts dur key size nals):');
    for i := 0 to sampleCount - 1 do
      begin
        si := rd.SampleInfo(vTrack, i);
        if si.Size < minSize then minSize := si.Size;
        if si.Size > maxSize then maxSize := si.Size;
        Inc(totalBytes, si.Size);
        if not rd.ReadSample(vTrack, i, pData, sz) then
          begin
            allSplit := False;
            Continue;
          end;
        SetLength(data, sz);
        if sz > 0 then
          Move(pData^, data[0], sz);
        if not StreamSplitLengthPrefixed(data, 4, nals) then
          begin
            allSplit := False;
            Continue;
          end;
        Inc(nalTotal, Length(nals));
        for j := 0 to High(nals) do
          begin
            nt := StreamNalType(ckH264, nals[j]);
            case nt of
              7: Inc(nSps);
              8: Inc(nPps);
              5: Inc(nIdr);
              1: Inc(nSlice);
            else
              Inc(nOther);
            end;
          end;
        if i < 5 then
          LogLine(Format('  #%02d pts=%d dur=%d key=%-5s size=%-5d nals=%d',
            [i, si.PTS, si.Duration, BoolToStr(si.IsKey, True), si.Size, Length(nals)]));
      end;

    avg := totalBytes / sampleCount;
    LogLine(Format('frame bytes: min=%d max=%d avg=%.1f total=%d',
      [minSize, maxSize, avg, totalBytes]));
    LogLine(Format('NAL histogram: total=%d IDR(5)=%d slice(1)=%d SPS(7)=%d PPS(8)=%d other=%d',
      [nalTotal, nIdr, nSlice, nSps, nPps, nOther]));

    Check(allSplit, 'all video samples split into NALs', Format('%d samples', [sampleCount]));
    Check(nalTotal >= sampleCount, 'NAL count >= frame count', IntToStr(nalTotal));
    Check(nSlice > 0, 'non-IDR slice NALs present', IntToStr(nSlice));
    Check(nIdr > 0, 'IDR key slice NALs present', IntToStr(nIdr));
    Check(nPps = 0, 'parameter sets carried in avcC, not repeated in samples', IntToStr(nPps));
    Check((minSize > 0) and (maxSize >= minSize) and (totalBytes > 0), 'frame size statistics',
      Format('%d..%d bytes', [minSize, maxSize]));
    Check(ti.KeyFrameCount >= 1, 'keyframe metadata', IntToStr(ti.KeyFrameCount));
  finally
    rd.Free;
  end;
  EndRun;
end;

function TBitstreamStatsLabForm.RunSmoke: Integer;
begin
  ActionRunAll(nil);
  if FailCount = 0 then
    Result := 0
  else
    Result := 1;
end;

end.