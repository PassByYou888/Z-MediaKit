{ ****************************************************************************** }
{ * Z.Container.Player                                                        * }
{ * ------------------------------------------------------------------------ * }
{ * Native audio/video player built on the Z.Container demux layer.           * }
{ *                                                                          * }
{ * Sync model ported conceptually from TFFMPEG_Player_Sync_Tool3 in          * }
{ * X:\ffmpeg\Z.FFMPEG.Player3.pas:                                           * }
{ *   - a sound track owns the media clock because the device knows exactly   * }
{ *     how many PCM frames it consumed;                                     * }
{ *   - when there is no sound, or the sound track has ended, the wall clock  * }
{ *     continues the timeline;                                               * }
{ *   - video frames later than the clock are dropped instead of being shown  * }
{ *     late, so a slow decode never creates a permanent A/V offset;          * }
{ *   - pause keeps the exact media position and resume restarts the device   * }
{ *     from the same PCM frame; seek repositions both clocks and cursors.    * }
{ *                                                                          * }
{ * Demuxing uses TContainerReaderBase (MP4/MKV/FLAC). Video is decoded by * }
{ * the native pure-Pascal H.264 / H.265 decoders, audio by Z.MiniAudio    * }
{ * (MP3/AAC/FLAC/Opus integrated codecs), and sound leaves through        * }
{ * Z.MiniAudio.Device.                                                    * }
{ ****************************************************************************** }

unit MediaKit.Player;

{$DEFINE FPC_DELPHI_MODE}
{$I ..\dep\Z.Define.inc}

interface

uses
  SysUtils, Classes, Math, SyncObjs,
  Z.Core, Z.MemoryRaster,
  MediaKit.Container.Types, MediaKit.Container.Codec, MediaKit.Container.Base,
  MediaKit.Container.MP4, MediaKit.Container.MKV, MediaKit.Container.FLAC,
  Z.h264.dec.Decoder, Z.h264.Image_LIB, Z.h264.Types,
  Z.h265.Types, Z.h265.Decoder, Z.h265.Image_LIB,
  Z.MiniAudio.Types, Z.MiniAudio.Device,
  Z.MiniAudio.Mp3, Z.MiniAudio.AAC, Z.MiniAudio.Flac, Z.MiniAudio.Opus;

type
  TContainerPlayerState = (cpsClosed, cpsReady, cpsPlaying, cpsPaused, cpsEnded);

  TContainerDecodedVideoFrame = record
    PTS: Double;
    Raster: TMRaster;
  end;

  { Self-contained native player. OpenFile pre-decodes the clip into video
    rasters and float32 PCM, Play drives a MiniAudio playback device, and the
    UI calls Update from a timer to pull the frame that matches the clock. }
  TContainerPlayer = class
  private
    FReader: TContainerReaderBase;
    FFileName: string;
    FLastError: string;

    FVideoTrack: Integer;
    FAudioTrack: Integer;
    FVideoInfo: TContainerTrackInfo;
    FAudioInfo: TContainerTrackInfo;

    FVideoFrames: array of TContainerDecodedVideoFrame;
    FVideoWidth: Integer;
    FVideoHeight: Integer;

    FAudioPcm: array of Single;
    FAudioFrames: Int64;          // decoded PCM frames available in FAudioPcm
    FAudioSampleRate: Integer;
    FAudioChannels: Integer;
    FAudioTotalFrames: Int64;     // clip frames; equals FAudioFrames when decoded

    FState: TContainerPlayerState;
    FContext: TmaContext;
    FDevice: TmaDevice;
    FAudioDeviceReady: Boolean;

    FLock: TCriticalSection;
    FAudioPosFrames: Int64;       // PCM frames really consumed by the callback
    FClockMedia: Double;          // last anchored media time (seconds)
    FClockTick: TTimeTick;        // wall tick matching FClockMedia
    FWallBaseSec: Double;         // video-only / fallback wall anchor
    FWallBaseTick: TTimeTick;

    FDurationSeconds: Double;
    FVideoCursor: Integer;        // next frame not yet examined by Update
    FShownIndex: Integer;
    FCurrentFrame: TMRaster;      // borrowed from FVideoFrames; do not free
    FLastPresentedPTS: Double;
    FPresentedFrames: Int64;
    FDroppedFrames: Int64;
    FDropThreshold: Double;       // late frames older than this are skipped
    FEarlyTolerance: Double;      // show a frame slightly before its PTS
    FVolume: Single;

    function GetState: TContainerPlayerState;
    function GetPlaying: Boolean;
    function GetPaused: Boolean;
    function GetEnded: Boolean;
    function GetHasVideo: Boolean;
    function GetHasAudio: Boolean;
    function GetPositionSeconds: Double;
    function GetCurrentFrame: TMRaster;
    function GetDecodedVideoFrameCount: Integer;
    function GetVolume: Single;
    procedure SetVolume(const AValue: Single);

    procedure ClearDecoded;
    function DecodeVideoTrack: Boolean;
    function DecodeAudioTrack: Boolean;
    function OpenAudioDevice: Boolean;
    procedure CloseAudioDevice;
    procedure AnchorClock(const ASeconds: Double);
    function GetMediaClock: Double;
    procedure DeviceAudioCallback(aUserData: Pointer; aOutput, aInput: Pointer;
      aFrameCount: ma_uint32);
  public
    constructor Create;
    destructor Destroy; override;

    { Opens an MP4/MKV container and pre-decodes its video/audio tracks. }
    function OpenFile(const AFileName: string): Boolean;
    procedure Close;

    { Starts or resumes playback. Starting from the end rewinds to zero. }
    function Play: Boolean;
    { Suspends the audio device (if any) and freezes the clock. }
    procedure Pause;
    { Stops playback and rewinds to the beginning. }
    procedure Stop;
    { Repositions audio cursor and video cursor to ASeconds. }
    function Seek(const ASeconds: Double): Boolean;
    { Called by the UI timer; picks the frame for the current media clock and
      drops late frames. Returns True when the presented frame changed. }
    function Update: Boolean;

    property FileName: string read FFileName;
    property LastError: string read FLastError;
    property State: TContainerPlayerState read GetState;
    property Playing: Boolean read GetPlaying;
    property Paused: Boolean read GetPaused;
    property Ended: Boolean read GetEnded;
    property HasVideo: Boolean read GetHasVideo;
    property HasAudio: Boolean read GetHasAudio;
    property VideoTrackIndex: Integer read FVideoTrack;
    property AudioTrackIndex: Integer read FAudioTrack;
    property VideoInfo: TContainerTrackInfo read FVideoInfo;
    property AudioInfo: TContainerTrackInfo read FAudioInfo;
    property VideoWidth: Integer read FVideoWidth;
    property VideoHeight: Integer read FVideoHeight;
    property VideoFrameCount: Integer read FVideoCursor;
    property DecodedVideoFrameCount: Integer read GetDecodedVideoFrameCount;
    property AudioSampleRate: Integer read FAudioSampleRate;
    property AudioChannels: Integer read FAudioChannels;
    property AudioFrameCount: Int64 read FAudioFrames;
    property AudioDeviceReady: Boolean read FAudioDeviceReady;
    property DurationSeconds: Double read FDurationSeconds;
    property PositionSeconds: Double read GetPositionSeconds;
    property CurrentFrame: TMRaster read GetCurrentFrame;
    property ShownFrameIndex: Integer read FShownIndex;
    property LastPresentedPTS: Double read FLastPresentedPTS;
    property PresentedFrames: Int64 read FPresentedFrames;
    property DroppedFrames: Int64 read FDroppedFrames;
    property DropThreshold: Double read FDropThreshold write FDropThreshold;
    property EarlyTolerance: Double read FEarlyTolerance write FEarlyTolerance;
    property Volume: Single read GetVolume write SetVolume;
  end;

implementation

{ -------------------------------------------------------------------------- }
{ TContainerPlayer                                                            }
{ -------------------------------------------------------------------------- }

constructor TContainerPlayer.Create;
begin
  inherited Create;
  FReader := nil;
  FLock := TCriticalSection.Create;
  FVideoTrack := -1;
  FAudioTrack := -1;
  FVideoWidth := 0;
  FVideoHeight := 0;
  FAudioSampleRate := 0;
  FAudioChannels := 0;
  FState := cpsClosed;
  FDropThreshold := 0.120;
  FEarlyTolerance := 0.015;
  FVolume := 1.0;
  FShownIndex := -1;
  FLastError := '';
end;

destructor TContainerPlayer.Destroy;
begin
  Close;
  FLock.Free;
  inherited Destroy;
end;

procedure TContainerPlayer.ClearDecoded;
var
  i: Integer;
begin
  for i := 0 to Length(FVideoFrames) - 1 do
    if FVideoFrames[i].Raster <> nil then
      DisposeObject(FVideoFrames[i].Raster);
  FVideoFrames := nil;
  FAudioPcm := nil;
  FCurrentFrame := nil;
  FVideoCursor := 0;
  FShownIndex := -1;
  FPresentedFrames := 0;
  FDroppedFrames := 0;
  FLastPresentedPTS := 0;
end;

procedure TContainerPlayer.CloseAudioDevice;
begin
  if FDevice <> nil then
    begin
      try
        FDevice.Stop;
      except
      end;
      ma_device_uninit(FDevice);
      FDevice := nil;
    end;
  if FContext <> nil then
    begin
      ma_context_uninit(FContext);
      FContext := nil;
    end;
  FAudioDeviceReady := False;
end;

procedure TContainerPlayer.Close;
begin
  CloseAudioDevice;
  ClearDecoded;
  FReader.Free;
  FReader := nil;
  FFileName := '';
  FVideoTrack := -1;
  FAudioTrack := -1;
  FillChar(FVideoInfo, SizeOf(FVideoInfo), 0);
  FillChar(FAudioInfo, SizeOf(FAudioInfo), 0);
  FAudioFrames := 0;
  FAudioTotalFrames := 0;
  FAudioSampleRate := 0;
  FAudioChannels := 0;
  FDurationSeconds := 0;
  FAudioPosFrames := 0;
  FState := cpsClosed;
  FLastError := '';
end;

function TContainerPlayer.DecodeVideoTrack: Boolean;
var
  sample: TContainerSample;
  data: PByte;
  dataSize: Int64;
  au: TByteBuffer;
  pts: Double;
  i, nalLen, sampleCount: Integer;
  frame: TContainerDecodedVideoFrame;
  h264Dec: TH264Decoder;
  h265Dec: TH265Decoder;
  img264: Z.h264.Image_LIB.TPlanarImage;
  img265: Z.h265.Types.TPlanarImage;
  raster: TMRaster;
begin
  Result := False;
  if (FVideoTrack < 0) or (FVideoTrack >= FReader.TrackCount) then
    begin
      FLastError := 'video track index is invalid';
      Exit;
    end;
  FVideoInfo := FReader.TrackInfo(FVideoTrack);
  FVideoWidth := FVideoInfo.Width;
  FVideoHeight := FVideoInfo.Height;
  sampleCount := Integer(FReader.SampleCount(FVideoTrack));
  if sampleCount <= 0 then
    begin
      FLastError := 'video track has no samples';
      Exit;
    end;

  h264Dec := nil;
  h265Dec := nil;
  try
    if FVideoInfo.Codec = ckH264 then
      begin
        h264Dec := TH264Decoder.Create;
        h264Dec.LoopFilterEnable := True;
      end
    else if FVideoInfo.Codec = ckH265 then
      h265Dec := TH265Decoder.Create
    else
      begin
        FLastError := 'unsupported video codec for native playback: ' +
          CodecKindName(FVideoInfo.Codec);
        Exit;
      end;

    SetLength(FVideoFrames, 0);
    for i := 0 to sampleCount - 1 do
      begin
        sample := FReader.SampleInfo(FVideoTrack, i);
        if not FReader.ReadSample(FVideoTrack, i, data, dataSize) then
          begin
            FLastError := Format('failed to read video sample %d: %s',
              [i, FReader.LastError]);
            Exit;
          end;
        if dataSize <= 0 then
          Continue;

        { Container samples are length-prefixed NAL units. Build one Annex-B
          access unit; prepend VPS/SPS/PPS from avcC/hvcC on every unit so the
          native decoder is self-contained after any seek/new instance. }
        au := TByteBuffer.Create;
        try
          if not AppendCodecPrivateAnnexB(au, FVideoInfo.Codec,
            FVideoInfo.CodecPrivate, nalLen) then
            begin
              FLastError := 'codec private data does not contain parameter sets';
              Exit;
            end;
          if not AppendSampleAnnexB(au, data, dataSize, nalLen) then
            begin
              FLastError := Format('malformed length-prefixed video sample %d', [i]);
              Exit;
            end;
          if au.Size = 0 then
            Continue;

          pts := 0;
          if FVideoInfo.Timescale > 0 then
            pts := sample.PTS / FVideoInfo.Timescale;

          raster := TMRaster.Create;
          try
            if h264Dec <> nil then
              begin
                if not h264Dec.DecodeBuffer(uint8_p(au.Data), au.Size) then
                  begin
                    DisposeObject(raster);
                    FLastError := Format('H.264 decode error at sample %d: %s',
                      [i, h264Dec.Error]);
                    Exit;
                  end;
                if h264Dec.PictureCount <= 0 then
                  begin
                    DisposeObject(raster);
                    Continue;
                  end;
                img264 := h264Dec.TakePicture(h264Dec.PictureCount - 1);
                h264Dec.ReleasePictures;
                try
                  if img264 = nil then
                    begin
                      DisposeObject(raster);
                      Continue;
                    end;
                  img264.SaveToRaster(raster);
                finally
                  DisposeObject(img264);
                end;
              end
            else
              begin
                img265 := nil;
                try
                  img265 := h265Dec.DecodeBuffer(au.Data, au.Size);
                except
                  on E: Core_Exception do
                    begin
                      DisposeObject(raster);
                      FLastError := Format('H.265 decode error at sample %d: %s',
                        [i, E.Message]);
                      Exit;
                    end;
                end;
                try
                  if img265 = nil then
                    begin
                      DisposeObject(raster);
                      Continue;
                    end;
                  PlanarToRaster(img265, raster);
                finally
                  img265.Free;
                end;
              end;
            frame.PTS := pts;
            frame.Raster := raster;
            SetLength(FVideoFrames, Length(FVideoFrames) + 1);
            FVideoFrames[Length(FVideoFrames) - 1] := frame;
            if (FVideoWidth <= 0) or (FVideoHeight <= 0) then
              begin
                FVideoWidth := raster.Width;
                FVideoHeight := raster.Height;
              end;
          except
            DisposeObject(raster);
            raise;
          end;
        finally
          au.Free;
        end;
      end;

    if Length(FVideoFrames) = 0 then
      begin
        FLastError := 'video track decoded no pictures';
        Exit;
      end;
    Result := True;
  finally
    if h264Dec <> nil then
      DisposeObject(h264Dec);
    if h265Dec <> nil then
      h265Dec.Free;
  end;
end;

function TContainerPlayer.DecodeAudioTrack: Boolean;
var
  i, sampleCount, ch: Integer;
  data: PByte;
  dataSize: Int64;
  raw: TByteBuffer;
  hdr: array[0..6] of Byte;
  hdrLen: Integer;
  dec: TmaMp3Decoder;
  res: ma_result;
  total, offset: Int64;
  got: UInt64;
  aacInfo: TmaAacStreamInfo;
  aacSamples: TmaSingleArray;
  err: string;
  ms: TCore_MemoryStream;
  flacPCM: TmaSingleArray;
  flacInfo: TmaFlacStreamInfo;
  opusDec: TmaOpusDecoder;
  opusBuf: TmaSingleArray;
  opusRet: Integer;
  preSkip, inRate, headCh: Integer;
  skipFrames: Int64;
begin
  Result := False;
  FAudioFrames := 0;
  FAudioPcm := nil;
  if (FAudioTrack < 0) or (FAudioTrack >= FReader.TrackCount) then
    begin
      FLastError := 'audio track index is invalid';
      Exit;
    end;
  FAudioInfo := FReader.TrackInfo(FAudioTrack);
  if not IsSupportedAudioCodec(FAudioInfo.Codec) then
    begin
      FLastError := 'unsupported audio codec for native playback: ' +
        CodecKindName(FAudioInfo.Codec);
      Exit;
    end;
  sampleCount := Integer(FReader.SampleCount(FAudioTrack));

  { MP3: concatenate raw frames so the bit reservoir carries across frames. }
  if FAudioInfo.Codec = ckMP3 then
    begin
      raw := TByteBuffer.Create;
      try
        for i := 0 to sampleCount - 1 do
          begin
            if not FReader.ReadSample(FAudioTrack, i, data, dataSize) then
              begin
                FLastError := Format('failed to read audio sample %d: %s',
                  [i, FReader.LastError]);
                Exit;
              end;
            raw.AddMemory(data, dataSize);
          end;
        if raw.Size = 0 then
          begin
            FLastError := 'audio track has no MP3 data';
            Exit;
          end;
        dec := nil;
        res := TmaMp3Decoder.InitMemory(raw.Data, NativeUInt(raw.Size), dec);
        if (res <> MA_SUCCESS) or (dec = nil) then
          begin
            FLastError := Format('MP3 decoder init failed (%d)', [Integer(res)]);
            Exit;
          end;
        try
          FAudioSampleRate := Integer(dec.SampleRate);
          FAudioChannels := Integer(dec.Channels);
          if (FAudioSampleRate <= 0) or (FAudioChannels <= 0) then
            begin
              FLastError := 'MP3 decoder reported invalid stream format';
              Exit;
            end;
          total := dec.LengthInPcmFrames;
          if total <= 0 then
            begin
              FLastError := 'MP3 stream contains no PCM frames';
              Exit;
            end;
          ch := FAudioChannels;
          SetLength(FAudioPcm, total * ch);
          offset := 0;
          while offset < total do
            begin
              res := dec.ReadPcmFrames(@FAudioPcm[offset * ch], total - offset, got);
              if got = 0 then Break;
              Inc(offset, Int64(got));
              if res = MA_AT_END then Break;
              if res <> MA_SUCCESS then
                begin
                  FLastError := Format('MP3 decode failed (%d) at frame %d',
                    [Integer(res), offset]);
                  Exit;
                end;
            end;
          if offset <= 0 then
            begin
              FLastError := 'MP3 decode produced no PCM frames';
              Exit;
            end;
          FAudioFrames := offset;
          FAudioTotalFrames := offset;
          if offset < total then SetLength(FAudioPcm, offset * ch);
          Result := True;
        finally
          dec.Free;
        end;
      finally
        raw.Free;
      end;
      Exit;
    end;

  { AAC: rebuild an ADTS stream from raw payloads and decode it in one pass. }
  if FAudioInfo.Codec = ckAAC then
    begin
      raw := TByteBuffer.Create;
      try
        for i := 0 to sampleCount - 1 do
          begin
            if not FReader.ReadSample(FAudioTrack, i, data, dataSize) then
              begin
                FLastError := Format('failed to read audio sample %d: %s',
                  [i, FReader.LastError]);
                Exit;
              end;
            if dataSize <= 0 then
              Continue;
            if dataSize > High(Integer) - 7 then
              begin
                FLastError := 'AAC sample is too large for ADTS framing';
                Exit;
              end;
            hdrLen := ma_aac_write_adts_header(FAudioInfo.SampleRate,
              FAudioInfo.Channels, Integer(dataSize), @hdr[0]);
            if hdrLen <> 7 then
              begin
                FLastError := 'failed to build ADTS header for AAC sample';
                Exit;
              end;
            raw.AddRaw(hdr[0], 7);
            raw.AddMemory(data, dataSize);
          end;
        if raw.Size = 0 then
          begin
            FLastError := 'audio track has no AAC data';
            Exit;
          end;
        if not ma_aac_decode_stream(raw.Data, raw.Size, aacInfo, aacSamples, err) then
          begin
            FLastError := 'AAC decode failed: ' + err;
            Exit;
          end;
      finally
        raw.Free;
      end;
      FAudioSampleRate := aacInfo.SampleRate;
      FAudioChannels := aacInfo.Channels;
      if (FAudioSampleRate <= 0) or (FAudioChannels <= 0) then
        begin
          FLastError := 'AAC decoder reported invalid stream format';
          Exit;
        end;
      SetLength(FAudioPcm, Length(aacSamples));
      if Length(aacSamples) > 0 then
        CopyPtr(@aacSamples[0], @FAudioPcm[0], Length(aacSamples) * SizeOf(Single));
      FAudioFrames := Length(FAudioPcm) div FAudioChannels;
      FAudioTotalFrames := FAudioFrames;
      Result := FAudioFrames > 0;
      if not Result then FLastError := 'AAC decode produced no PCM frames';
      Exit;
    end;

  { FLAC: canonical CodecPrivate is a valid fLaC metadata prefix; append the
    frames and run the native decoder. }
  if FAudioInfo.Codec = ckFLAC then
    begin
      raw := TByteBuffer.Create;
      try
        if Length(FAudioInfo.CodecPrivate) >= 42 then
          raw.AddBytes(FAudioInfo.CodecPrivate);
        for i := 0 to sampleCount - 1 do
          begin
            if not FReader.ReadSample(FAudioTrack, i, data, dataSize) then
              begin
                FLastError := Format('failed to read audio sample %d: %s',
                  [i, FReader.LastError]);
                Exit;
              end;
            raw.AddMemory(data, dataSize);
          end;
        if raw.Size < 42 then
          begin
            FLastError := 'FLAC track has no valid STREAMINFO/codec private';
            Exit;
          end;
        ms := TCore_MemoryStream.Create;
        try
          ms.WriteBuffer(raw.Data^, raw.Size);
          ms.Position := 0;
          if not ma_flac_decode_stream_to_pcm_f32(ms, flacPCM, flacInfo, err) then
            begin
              FLastError := 'FLAC decode failed: ' + err;
              Exit;
            end;
        finally
          ms.Free;
        end;
      finally
        raw.Free;
      end;
      FAudioSampleRate := flacInfo.SampleRate;
      FAudioChannels := flacInfo.Channels;
      if (FAudioSampleRate <= 0) or (FAudioChannels <= 0) or
        (Length(flacPCM) = 0) then
        begin
          FLastError := 'FLAC decoder reported no PCM frames';
          Exit;
        end;
      SetLength(FAudioPcm, Length(flacPCM));
      if Length(flacPCM) > 0 then
        CopyPtr(@flacPCM[0], @FAudioPcm[0],
          Length(flacPCM) * SizeOf(Single));
      FAudioFrames := Length(FAudioPcm) div FAudioChannels;
      FAudioTotalFrames := FAudioFrames;
      Result := FAudioFrames > 0;
      if not Result then FLastError := 'FLAC decode produced no PCM frames';
      Exit;
    end;

  { Opus: decode packets one by one with the native CELT decoder. }
  if FAudioInfo.Codec = ckOpus then
    begin
      ch := FAudioInfo.Channels;
      if (ch < 1) or (ch > 2) then ch := 2;
      if ma_opus_parse_opus_head(FAudioInfo.CodecPrivate, headCh, inRate, preSkip) then
        skipFrames := preSkip
      else
        skipFrames := 0;
      opusDec := TmaOpusDecoder.Create(ch, 48000);
      try
        FAudioPcm := nil;
        FAudioFrames := 0;
        for i := 0 to sampleCount - 1 do
          begin
            if not FReader.ReadSample(FAudioTrack, i, data, dataSize) then
              begin
                FLastError := Format('failed to read audio sample %d: %s',
                  [i, FReader.LastError]);
                Exit;
              end;
            if dataSize <= 0 then Continue;
            opusBuf := nil;
            opusRet := 0;
            if not opusDec.DecodePacket(data, Integer(dataSize), opusBuf,
              opusRet, err) then
              begin
                FLastError := Format('Opus decode failed at sample %d: %s',
                  [i, err]);
                Exit;
              end;
            if opusRet > 0 then
              begin
                offset := Int64(FAudioFrames);
                SetLength(FAudioPcm, (offset + opusRet) * ch);
                CopyPtr(@opusBuf[0], @FAudioPcm[offset * ch],
                  opusRet * ch * SizeOf(Single));
                Inc(FAudioFrames, opusRet);
              end;
          end;
      finally
        opusDec.Free;
      end;
      if (skipFrames > 0) and (FAudioFrames > skipFrames) then
        begin
          SetLength(FAudioPcm, (FAudioFrames - skipFrames) * ch);
          CopyPtr(@FAudioPcm[skipFrames * ch], @FAudioPcm[0],
            (FAudioFrames - skipFrames) * ch * SizeOf(Single));
          FAudioFrames := FAudioFrames - skipFrames;
        end;
      FAudioSampleRate := 48000;
      FAudioChannels := ch;
      FAudioTotalFrames := FAudioFrames;
      Result := FAudioFrames > 0;
      if not Result then FLastError := 'Opus decode produced no PCM frames';
      Exit;
    end;
end;

function TContainerPlayer.OpenAudioDevice: Boolean;
var
  ccfg: ma_context_config;
  dcfg: ma_device_config;
  res: ma_result;
  cb: TmaDeviceDataCallback;
begin
  Result := False;
  FAudioDeviceReady := False;
  if (not HasAudio) or (FAudioFrames <= 0) then
    begin
      Result := True; // no audio track: video-only playback uses the wall clock
      Exit;
    end;
  try
    if FContext = nil then
      begin
        ccfg := ma_context_config_init;
        res := ma_context_init(ccfg, FContext);
        if (res <> MA_SUCCESS) or (FContext = nil) then
          begin
            FLastError := 'MiniAudio context init failed: ' +
              string(ma_result_description(res));
            Exit;
          end;
      end;
    if FDevice = nil then
      begin
        dcfg := ma_device_config_init(ma_device_type_playback);
        dcfg.SampleRate := FAudioSampleRate;
        dcfg.PeriodSizeInMilliseconds := 10;
        dcfg.Playback.Format := ma_format_f32;
        dcfg.Playback.Channels := FAudioChannels;
        { Both FPC (Delphi mode) and Delphi accept the bare method identifier
          for a procedural field; the @ operator is rejected in Delphi mode. }
        cb := DeviceAudioCallback;
        dcfg.DataCallback := cb;
        res := ma_device_init(FContext, dcfg, FDevice);
        if (res <> MA_SUCCESS) or (FDevice = nil) then
          begin
            FLastError := 'MiniAudio device init failed: ' +
              string(ma_result_description(res));
            FDevice := nil;
            Exit;
          end;
      end;
    res := ma_device_start(FDevice);
    if res <> MA_SUCCESS then
      begin
        FLastError := 'MiniAudio device start failed: ' +
          string(ma_result_description(res));
        Exit;
      end;
    FAudioDeviceReady := True;
    Result := True;
  except
    on E: Core_Exception do
      begin
        FLastError := 'audio device error: ' + E.Message;
        Result := False;
      end;
  end;
end;

procedure TContainerPlayer.AnchorClock(const ASeconds: Double);
begin
  FClockMedia := ASeconds;
  FClockTick := GetTimeTick;
  FWallBaseSec := ASeconds;
  FWallBaseTick := FClockTick;
end;

function TContainerPlayer.GetMediaClock: Double;
var
  tick: TTimeTick;
  pos: Int64;
  audioSec, elapsed: Double;
begin
  tick := GetTimeTick;
  if HasAudio and FAudioDeviceReady then
    begin
      FLock.Enter;
      try
        pos := FAudioPosFrames;
      finally
        FLock.Leave;
      end;
      audioSec := pos / FAudioSampleRate;
      if pos < FAudioTotalFrames then
        begin
          { Audio device is still the master clock. Re-anchor on every read; if
            the device later stalls, extrapolation starts from this anchor. }
          FClockMedia := audioSec;
          FClockTick := tick;
          Result := audioSec;
          Exit;
        end;
      { The sound track ended before the picture: continue with the wall
        clock from the anchor so remaining video frames still play. }
      elapsed := (tick - FClockTick) / 1000.0;
      Result := FClockMedia + elapsed;
      Exit;
    end;
  elapsed := (tick - FWallBaseTick) / 1000.0;
  Result := FWallBaseSec + elapsed;
end;

function TContainerPlayer.OpenFile(const AFileName: string): Boolean;
var
  i, n: Integer;
  ti: TContainerTrackInfo;
  fs: TCore_FileStream;
  inputStream: TCore_Stream;
  header: TBytes;
  rd: TContainerReaderBase;
  vDur, aDur: Double;
begin
  Result := False;
  Close;
  if not FileExists(AFileName) then
    begin
      FLastError := 'file not found: ' + AFileName;
      Exit;
    end;
  try
    { Detect container format using the same magic test as the facade, then
      transfer the single file stream into the format reader. }
    fs := TCore_FileStream.Create(AFileName, fmOpenRead or fmShareDenyWrite);
    try
      fs.Position := 0;
      n := Integer(Min(Int64(16), fs.Size));
      if n <= 0 then
        begin
          FLastError := 'input file is empty';
          Exit;
        end;
      SetLength(header, n);
      fs.ReadBuffer(header[0], n);
      rd := nil;
      if (Length(header) >= 4) and (header[0] = Ord('f')) and
        (header[1] = Ord('L')) and (header[2] = Ord('a')) and
        (header[3] = Ord('C')) then
        rd := TFLACContainerReader.Create
      else if (Length(header) >= 4) and (header[0] = $1A) and (header[1] = $45) and
        (header[2] = $DF) and (header[3] = $A3) then
        rd := TMKVReader.Create
      else if (Length(header) >= 8) and (header[4] = Ord('f')) and
        (header[5] = Ord('t')) and (header[6] = Ord('y')) and
        (header[7] = Ord('p')) then
        rd := TMP4Reader.Create
      else
        begin
          FLastError := 'unrecognized container format';
          Exit;
        end;
      fs.Position := 0;
      inputStream := fs;
      fs := nil;
      if not rd.OpenStream(inputStream, True) then
        begin
          FLastError := rd.LastError;
          rd.Free;
          Exit;
        end;
    finally
      if fs <> nil then
        fs.Free;
    end;
    FReader := rd;
    FFileName := AFileName;

    for i := 0 to FReader.TrackCount - 1 do
      begin
        ti := FReader.TrackInfo(i);
        if (ti.Kind = tkVideo) and (FVideoTrack < 0) then
          FVideoTrack := i
        else if (ti.Kind = tkAudio) and (FAudioTrack < 0) then
          FAudioTrack := i;
      end;
    if (FVideoTrack < 0) and (FAudioTrack < 0) then
      begin
        FLastError := 'container has no playable audio or video track';
        Exit;
      end;

    if (FVideoTrack >= 0) and (not DecodeVideoTrack) then
      Exit;
    if (FAudioTrack >= 0) and (not DecodeAudioTrack) then
      Exit;

    vDur := 0;
    aDur := 0;
    if Length(FVideoFrames) > 0 then
      vDur := FVideoFrames[Length(FVideoFrames) - 1].PTS;
    if Length(FVideoFrames) > 1 then
      vDur := vDur + (FVideoFrames[Length(FVideoFrames) - 1].PTS -
        FVideoFrames[Length(FVideoFrames) - 2].PTS)
    else if Length(FVideoFrames) = 1 then
      vDur := vDur + 0.04;
    if FAudioSampleRate > 0 then
      aDur := FAudioFrames / FAudioSampleRate;
    FDurationSeconds := Max(vDur, aDur);
    if FDurationSeconds <= 0 then
      FDurationSeconds := 0.001;

    FAudioPosFrames := 0;
    FVideoCursor := 0;
    FShownIndex := -1;
    FCurrentFrame := nil;
    AnchorClock(0);
    FState := cpsReady;
    Result := True;
  except
    on E: Core_Exception do
      begin
        FLastError := 'open error: ' + E.Message;
        Close;
        Result := False;
      end;
  end;
end;

function TContainerPlayer.Play: Boolean;
var
  pos: Double;
begin
  Result := False;
  FLastError := '';
  if FState = cpsClosed then
    begin
      FLastError := 'no file is open';
      Exit;
    end;
  if FState = cpsEnded then
    begin
      if not Seek(0) then
        Exit;
    end;
  if FState = cpsPlaying then
    begin
      Result := True;
      Exit;
    end;

  pos := GetPositionSeconds;
  AnchorClock(pos);
  if HasAudio then
    begin
      if not OpenAudioDevice then
        begin
          { Keep the picture playable even when no sound endpoint exists. }
          FAudioDeviceReady := False;
        end;
    end;
  FState := cpsPlaying;
  Result := True;
end;

procedure TContainerPlayer.Pause;
var
  pos: Double;
begin
  if FState <> cpsPlaying then
    Exit;
  pos := GetPositionSeconds;
  if FDevice <> nil then
    FDevice.Stop;
  AnchorClock(pos);
  FState := cpsPaused;
end;

procedure TContainerPlayer.Stop;
begin
  if FState = cpsClosed then
    Exit;
  if FDevice <> nil then
    FDevice.Stop;
  FAudioPosFrames := 0;
  FVideoCursor := 0;
  FShownIndex := -1;
  FCurrentFrame := nil;
  FLastPresentedPTS := 0;
  AnchorClock(0);
  FState := cpsReady;
end;

function TContainerPlayer.Seek(const ASeconds: Double): Boolean;
var
  target: Double;
  i: Integer;
  pos: Int64;
begin
  Result := False;
  if FState = cpsClosed then
    begin
      FLastError := 'no file is open';
      Exit;
    end;
  target := ASeconds;
  if target < 0 then
    target := 0;
  if target > FDurationSeconds then
    target := FDurationSeconds;

  if HasAudio and (FAudioSampleRate > 0) then
    begin
      pos := Round(target * FAudioSampleRate);
      if pos < 0 then
        pos := 0;
      if pos > FAudioTotalFrames then
        pos := FAudioTotalFrames;
      FLock.Enter;
      try
        FAudioPosFrames := pos;
      finally
        FLock.Leave;
      end;
    end;

  i := 0;
  while (i < Length(FVideoFrames)) and
    (FVideoFrames[i].PTS < target - 0.0005) do
    Inc(i);
  FVideoCursor := i;
  FShownIndex := -1;
  FCurrentFrame := nil;
  FLastPresentedPTS := target;
  AnchorClock(target);
  { A seek while ended returns to a paused/ready state so Play resumes. }
  if FState = cpsEnded then
    FState := cpsPaused;
  Result := True;
end;

function TContainerPlayer.Update: Boolean;
var
  clock: Double;
  oldShown: Integer;
  best: Integer;
  chosen: Integer;
begin
  Result := False;
  if (not HasVideo) then
    Exit;
  if FState = cpsPaused then
    clock := GetPositionSeconds
  else if FState = cpsPlaying then
    clock := GetMediaClock
  else
    Exit;
  if clock > FDurationSeconds then
    clock := FDurationSeconds;

  { Port of the Player3 pacing rule: advance to the newest frame whose PTS is
    not in the future; frames that are more than DropThreshold late are
    skipped (counted as dropped) instead of extending the lag. }
  chosen := -1;
  while (FVideoCursor < Length(FVideoFrames)) and
    (FVideoFrames[FVideoCursor].PTS <= clock + FEarlyTolerance) do
    begin
      best := FVideoCursor;
      if FVideoFrames[best].PTS < clock - FDropThreshold then
        begin
          Inc(FDroppedFrames);
          Inc(FVideoCursor);
          Continue;
        end;
      chosen := best;
      Inc(FVideoCursor);
    end;

  if chosen >= 0 then
    begin
      oldShown := FShownIndex;
      FShownIndex := chosen;
      FCurrentFrame := FVideoFrames[chosen].Raster;
      FLastPresentedPTS := FVideoFrames[chosen].PTS;
      Inc(FPresentedFrames);
      Result := FShownIndex <> oldShown;
    end;

  if FState = cpsPlaying then
    begin
      if (not HasAudio) or (not FAudioDeviceReady) then
        begin
          { In wall-clock mode the end must be detected here, since there is
            no audio callback to advance the clock past the last frame. }
          if (clock >= FDurationSeconds - 0.0005) and
            (FVideoCursor >= Length(FVideoFrames)) then
            begin
              FClockMedia := FDurationSeconds;
              FClockTick := GetTimeTick;
              FState := cpsEnded;
              Result := True;
            end;
        end
      else if (FVideoCursor >= Length(FVideoFrames)) and
        (clock >= FDurationSeconds - 0.0005) then
        begin
          FClockMedia := FDurationSeconds;
          FClockTick := GetTimeTick;
          FState := cpsEnded;
          if FDevice <> nil then
            FDevice.Stop;
          Result := True;
        end;
    end;
end;

procedure TContainerPlayer.DeviceAudioCallback(aUserData: Pointer; aOutput,
  aInput: Pointer; aFrameCount: ma_uint32);
var
  dst, src: PSingle;
  n, i, ch, bpf: Integer;
  avail: Int64;
  vol: Single;
begin
  if aOutput = nil then
    Exit;
  ch := FAudioChannels;
  if ch <= 0 then
    ch := 1;
  bpf := Integer(aFrameCount) * ch;
  { SizeInt is FPC-only; the plain Integer product works in both compilers. }
  FillChar(aOutput^, bpf * SizeOf(Single), 0);
  if (FAudioFrames <= 0) or (Length(FAudioPcm) = 0) then
    Exit;
  FLock.Enter;
  try
    avail := FAudioTotalFrames - FAudioPosFrames;
    if avail <= 0 then
      Exit;
    n := Integer(aFrameCount);
    if Int64(n) > avail then
      n := Integer(avail);
    if n <= 0 then
      Exit;
    dst := PSingle(aOutput);
    src := @FAudioPcm[FAudioPosFrames * ch];
    vol := FVolume;
    if vol <> 1.0 then
      begin
        for i := 0 to n * ch - 1 do
          begin
            dst^ := src^ * vol;
            Inc(dst);
            Inc(src);
          end;
      end
    else
      CopyPtr(src, dst, n * ch * SizeOf(Single));
    Inc(FAudioPosFrames, n);
  finally
    FLock.Leave;
  end;
end;

function TContainerPlayer.GetState: TContainerPlayerState;
begin
  Result := FState;
end;

function TContainerPlayer.GetPlaying: Boolean;
begin
  Result := FState = cpsPlaying;
end;

function TContainerPlayer.GetPaused: Boolean;
begin
  Result := FState = cpsPaused;
end;

function TContainerPlayer.GetEnded: Boolean;
begin
  Result := FState = cpsEnded;
end;

function TContainerPlayer.GetHasVideo: Boolean;
begin
  Result := FVideoTrack >= 0;
end;

function TContainerPlayer.GetHasAudio: Boolean;
begin
  Result := FAudioTrack >= 0;
end;

function TContainerPlayer.GetPositionSeconds: Double;
begin
  if FState = cpsClosed then
  begin
    Result := 0;
    Exit;
  end;
  if FState = cpsPlaying then
    Result := GetMediaClock
  else
    Result := FClockMedia;
  if Result < 0 then
    Result := 0;
  if Result > FDurationSeconds then
    Result := FDurationSeconds;
end;

function TContainerPlayer.GetDecodedVideoFrameCount: Integer;
begin
  Result := Length(FVideoFrames);
end;

function TContainerPlayer.GetCurrentFrame: TMRaster;
begin
  Result := FCurrentFrame;
end;

function TContainerPlayer.GetVolume: Single;
begin
  FLock.Enter;
  try
    Result := FVolume;
  finally
    FLock.Leave;
  end;
end;

procedure TContainerPlayer.SetVolume(const AValue: Single);
begin
  FLock.Enter;
  try
    if AValue < 0 then
      FVolume := 0
    else if AValue > 1 then
      FVolume := 1
    else
      FVolume := AValue;
  finally
    FLock.Leave;
  end;
end;

end.
