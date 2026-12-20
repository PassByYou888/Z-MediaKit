unit Z.FFMPEG.Player1;

{ ****************************************************************************** }
{ * FFmpeg player, synchronous pull model                                       * }
{ ****************************************************************************** }
(*
 * One video stream and one audio stream are decoded into
 *   - a queue of BGRA rasters (the picture side), and
 *   - a BASS push stream fed with float stereo fragments (the sound side),
 * and Update() decides which raster to show next.
 *
 * The old version timed the picture with a wall clock that started at the
 * first *decoded* frame while the sound played on the sound card clock, and
 * compared the two exactly once. That is the origin of the "picture and sound
 * drift apart" reports. The port keeps every public name but replaces the
 * timing model; the numbers below match docs/kb/40-player1.md.
 *
 * Sync model:
 *  1. Every fragment stores seconds (best_effort_timestamp / pts x time base,
 *     minus stream start_time), never a raw pts with an implicit unit.
 *  2. When audio is playing the master clock is the audio itself:
 *     master = AudioBasePTS + bytes played / (44100*2*4). The picture follows
 *     the sound card, so sound card drift cannot separate them.
 *  3. Without audio the master clock is wall time, but StartWall is taken at
 *     the first *shown* frame, not at the first decoded one.
 *  4. Playback start aligns the audio queue to the first video frame: fragments
 *     before VideoBasePTS (+ user delay) are dropped, the first kept fragment
 *     becomes AudioBasePTS and is queued, and nothing is skipped afterwards
 *     (the old code dropped the fragment that covered "now", a systematic
 *     23 ms offset at 44.1 kHz).
 *  5. Frames that are more than LateDrop behind the master are dropped instead
 *     of being shown one per call, which is what made the picture walk behind
 *     after any decode hiccup.
 *  6. Audio is fed while playing; more than MaxAudioLead ahead of the master is
 *     dropped with a log line rather than growing memory without bound.
 *
 * Other fixed defects:
 *  7. AVCodecContext is owned per stream (alloc + parameters_to_context + free).
 *  8. av_image_alloc / av_frame_alloc / av_packet_alloc replace the removed
 *     avpicture_* and av_free family; BGRA buffer comes from data[0] because
 *     av_image_alloc returns the size in 9.0.
 *  9. swr uses av_channel_layout_* + swr_alloc_set_opts2 (channels/oswr opts
 *     are gone) and converts with an out_count expressed in *samples*.
 *     The old code passed a byte count as a sample count, an 8x overflow.
 * 10. ReadFrameAndDecode is a loop that polls both decoders before reading a
 *     packet; AVERROR_EAGAIN no longer recurses, AVERROR_EOF drains instead of
 *     flushing and continuing.
 * 11. Close frees contexts/frames/packet and resets Ready; OpenURL closes the
 *     previous file first and frees the option dictionary.
 * 12. Seek seeks on the video stream with AVSEEK_FLAG_BACKWARD, flushes both
 *     decoders and drops the frames before the target; the first frame at or
 *     after it is delivered by the next call.
 * 13. Info functions survive a closed player; frame counts fall back to
 *     duration x PSF.
 *)

{$IFDEF FPC}
  {$MODE DELPHI}
  {$H+}
{$ENDIF}

interface

uses SysUtils, Math,
{$IFDEF FPC}
  Z.FPC.GenericList,
{$ENDIF FPC}
  Z.Core, Z.PascalStrings, Z.UPascalStrings, Z.UnicodeMixedLib,
  Z.MemoryStream, Z.MemoryRaster,
  Z.Geometry2D,
  Z.Status,
  Z.FFMPEG, Z.FFMPEG.GPU, Z.Sound.Bass.API;

type
  TFFMPEG_Player_Extract_Tool = class;

  TFFMPEG_Player_Video_Transform = class(TCore_Object_Intermediate)
  private
    FrameRGB: PAVFrame;
    FrameRGB_buffer: PByte;
    FSWS_CTX: PSwsContext;
  public
    Trigger: TFFMPEG_Player_Extract_Tool;
    Width, Height: integer;
    Ready: Boolean;
    constructor Create(Trigger_: TFFMPEG_Player_Extract_Tool; Width_, Height_: TGeoFloat);
    destructor Destroy; override;
    procedure Transform(Input: PAVFrame; Output: TRaster; CopyFrame_: Boolean);
  end;

  TFFMPEG_Audio_Transform = class(TCore_Object_Intermediate)
  private type
    TBASS_Frag_Order_Decl = TOrderStruct<TMem64>;

    TBASS_Frag_Order = class(TBASS_Frag_Order_Decl)
    public
      procedure DoFree(var Data: TMem64); override;
    end;

    TBASS_Proc_Data = record
      Owner: TFFMPEG_Audio_Transform;
      BASS_FRAG_Order: TBASS_Frag_Order;
      Critical: TCritical;
    end;

    PBASS_Proc_Data = ^TBASS_Proc_Data;
  private
    FSWR_CTX: PSwrContext;
    FBuff: TMem64;
    FBassData: TBASS_Proc_Data;
    FBASS_STREAM: HSTREAM;
    function Output_Capacity_Samples: integer;
    function Convert_To_Buffer(Input: PAVFrame): integer;
  public
    Trigger: TFFMPEG_Player_Extract_Tool;
    Ready: Boolean;
    constructor Create(Trigger_: TFFMPEG_Player_Extract_Tool);
    destructor Destroy; override;
    property Buff: TMem64 read FBuff;
    procedure TransformTo(Input: PAVFrame; Output: TMem64);
    function FlushFrame(Input: PAVFrame): integer; overload;
    procedure Flush(p: PByte; siz: integer); overload;
    procedure Flush(Mem_: TMem64); overload;
    procedure Clear;
    function Prepare: Boolean;
    function Play(restart_: Boolean): Boolean;
    procedure Stop;
    function isPrepare: Boolean;
    function isPlaying: Boolean;
    function isWaiting: Boolean;
    { Seconds of audio the sound card has actually consumed since the stream
      started. Zero when BASS is not driving the stream. }
    function Played_Seconds: Double;
  end;

  TFFMPEG_Player_Sync_Tool = class(TCore_Object_Intermediate)
  public type
    TRaster_Frag = record
      PTS: Double;
      VideoData: TMRaster;
    end;

    TRaster_Frag_Order_Decl = TOrderStruct<TRaster_Frag>;

    TRaster_Frag_Order = class(TRaster_Frag_Order_Decl)
    public
      procedure DoFree(var Data: TRaster_Frag); override;
    end;

    TAudio_Frag = record
      PTS: Double;
      AudioData: TMem64;
    end;

    TAudio_Frag_Order_Decl = TOrderStruct<TAudio_Frag>;

    TAudio_Frag_Order = class(TAudio_Frag_Order_Decl)
    public
      procedure DoFree(var Data: TAudio_Frag); override;
    end;
  protected
    TrackerSeedTime: TTimeTick;
    AudioDelay: Double;
    ATB, VTB: Double;
    VideoTrans: TFFMPEG_Player_Video_Transform;
    AudioTrans: TFFMPEG_Audio_Transform;
    FRealTimeMode: Boolean;
    procedure SetRealTimeMode(const Value: Boolean);
  private
    FStarted: Boolean;
    FStartWall: TTimeTick;
    FVideoBasePTS: Double;
    FAudioBasePTS: Double;
    FAudioClock: Boolean;
    FLastMaster: Double;
    FDroppedVideo: Int64;
    FDroppedAudio: Int64;
    procedure StartPlayback();
    function Master_Time(): Double;
    function Frame_PTS(F_: PAVFrame): Double;
  public
    Player: TFFMPEG_Player_Extract_Tool;
    Raster_Frag_Order: TRaster_Frag_Order;
    Audio_Frag_Order: TAudio_Frag_Order;
    constructor Create(Player_: TFFMPEG_Player_Extract_Tool; Width_, Height_: TGeoFloat);
    destructor Destroy; override;
    procedure ProcessVideo(F_: PAVFrame);
    procedure ProcessAudio(F_: PAVFrame);
    procedure FixedAudioSync(AudioDelay_: Double);
    function Update(raster: TRaster): Boolean;
    property RealTimeMode: Boolean read FRealTimeMode write SetRealTimeMode;
    { Diagnostics: frames dropped because they were too late, audio fragments
      dropped because the decoder ran too far ahead. }
    property Dropped_Video_Frames: Int64 read FDroppedVideo;
    property Dropped_Audio_Fragments: Int64 read FDroppedAudio;
    { Read-only access to the converters, for hosts that render or meter the
      output themselves. }
    property Video_Transform: TFFMPEG_Player_Video_Transform read VideoTrans;
    property Audio_Transform: TFFMPEG_Audio_Transform read AudioTrans;
  end;

  TDecode_State = (dsVideo, dsAudio, dsIgnore, dsError);
  TOn_Frame = procedure(Sender: TFFMPEG_Player_Extract_Tool; Frame: PAVFrame) of object;

  TFFMPEG_Player_Extract_Tool = class(TCore_Object_Intermediate)
  private
    FURL: TPascalString;
    FFormatCtx: PAVFormatContext;
    FVideoCodecCtx: PAVCodecContext;
    FAudioCodecCtx: PAVCodecContext;
    FVideoCodec: PAVCodec;
    FAudioCodec: PAVCodec;
    FVideoFrame: PAVFrame;
    FAudioFrame: PAVFrame;
    FVideoStreamIndex: integer;
    FAudioStreamIndex: integer;
    FVideoStream: PAVStream;
    FAudioStream: PAVStream;
    FPacket: PAVPacket;
    FDraining: Boolean;
    FPendingVideo: Boolean;
    FPendingAudio: Boolean;
    FSentEOF_Video: Boolean;
    FSentEOF_Audio: Boolean;
    FVideoDrained: Boolean;
    FAudioDrained: Boolean;
    { Hardware decoding state of the video stream: the device the context was
      opened on, the device pixel format, the system memory mirror, and the
      format the scaler was last built for (a hardware decoder that does not
      engage hands out the software format at the first frame). }
    FGPU_SW_Frame: PAVFrame;
    FGPU_Device_Ref: PAVBufferRef;
    FSWS_Src_Fmt: TAVPixelFormat;
    function FrameTime(F_: PAVFrame; ST: PAVStream): Double;
    { Frame time for the current video frame, never negative.

      Raw elementary streams carry no timestamps at all: FrameTimeOf answers
      -1, and the old code then left Current_VideoStream_Time at 0 - every
      frame reached the sync tool stamped 0, the late-drop rule discarded
      what it considered stale, and a 2 s clip finished in under a second
      while the progress stayed at zero. Rebuild a monotonic timeline from the
      decoded frame counter and the frame rate, exactly as Player2 and
      Z.FFMPEG.Reader do. Container timestamps always win when they exist. }
    function VideoFrameTime(F_: PAVFrame): Double;
    function Publish_Video: TDecode_State;
    function Publish_Audio: TDecode_State;
    function Receive_Video(Fire_Event: Boolean): TDecode_State;
    function Receive_Audio(Fire_Event: Boolean): TDecode_State;
    function ReadFrameInternal(Fire_Event: Boolean): TDecode_State;
  public
    // state
    Current_VideoStream_Time: Double;
    Current_AudioStream_Time: Double;
    Current_Video_Frame: Int64;
    Current_Audio_Frame: Int64;
    Current_Video_Packet_Num: Int64;
    Current_Audio_Packet_Num: Int64;
    Width, Height: integer;
    Ready: Boolean;
    // param
    Enabled_Video, Enabled_Audio: Boolean;
    OnVideo, OnAudio: TOn_Frame;
    { The single GPU switch, same as in the reader, the writer and Player2.
      Set it before OpenURL, or let FFMPEG_GPU_Default decide. The three
      observations below say what really happened. }
    FGPU_Requested: Boolean;
    FGPU_Active: Boolean;
    FGPU_Backend: string;
    FGPU_Pix_Fmt: TAVPixelFormat;
    FGPU_Device_Type: integer;
    property URL: TPascalString read FURL;

    property GPU: Boolean read FGPU_Requested write FGPU_Requested;
    property GPU_Active: Boolean read FGPU_Active;
    property GPU_Backend: string read FGPU_Backend;

    constructor Create(const URL_: TPascalString);
    destructor Destroy; override;
    function OpenURL(const URL_: TPascalString): Boolean;
    function ReadFrameAndDecode(): TDecode_State;
    procedure Close;
    procedure Seek(second: Double);

    // video info
    function VideoTotal: Double;
    function CurrentVideoStream_Total_Frame: Int64;
    function CurrentVideoStream_PerSecond_Frame(): Double;
    function CurrentVideoStream_PerSecond_FrameRound(): integer;
    property VideoPSF: Double read CurrentVideoStream_PerSecond_Frame;

    // Audio info
    function AudioTotal: Double;
    function CurrentAudioStream_Total_Frame: Int64;
    function CurrentAudioStream_PerSecond_Frame(): Double;
    function CurrentAudioStream_PerSecond_FrameRound(): integer;
    property AudioPSF: Double read CurrentAudioStream_PerSecond_Frame;

    // codec
    property VideoCodec: PAVCodec read FVideoCodec;
    property VideoCodecCtx: PAVCodecContext read FVideoCodecCtx;
    property VideoFrame: PAVFrame read FVideoFrame;
    property VideoStream: PAVStream read FVideoStream;
    property VideoStreamIndex: integer read FVideoStreamIndex;
    property AudioCodec: PAVCodec read FAudioCodec;
    property AudioCodecCtx: PAVCodecContext read FAudioCodecCtx;
    property AudioFrame: PAVFrame read FAudioFrame;
    property AudioStream: PAVStream read FAudioStream;
    property AudioStreamIndex: integer read FAudioStreamIndex;
  end;

function DO_BASS_STREAMPROC(Handle: HSTREAM; Buff: Pointer; siz_: DWord; User_: Pointer): DWord; {$IFDEF MSWINDOWS}stdcall{$ELSE}cdecl{$ENDIF};

implementation

const
  C_Out_Rate = 44100;      // BASS stream rate
  C_Out_Channels = 2;      // BASS stream channels
  C_Out_Sample_Size = 4;   // AV_SAMPLE_FMT_FLT
  C_Bytes_Per_Second = C_Out_Rate * C_Out_Channels * C_Out_Sample_Size;
  C_Late_Drop = 0.20;      // a frame this far behind is skipped
  C_Max_Audio_Lead = 2.0;  // decoder must not queue more than this
  C_Start_Tolerance = 0.04;

{ Audio callback: the sound card asks for siz_ bytes and we hand out queued
  fragments. A short return means underrun; BASS then repeats/zeros, which is
  visible through isWaiting(). }
function DO_BASS_STREAMPROC(Handle: HSTREAM; Buff: Pointer; siz_: DWord; User_: Pointer): DWord; {$IFDEF MSWINDOWS}stdcall{$ELSE}cdecl{$ENDIF};
var
  BASS_Data_: TFFMPEG_Audio_Transform.PBASS_Proc_Data;
  p: PByte;
  L: DWord;
  m64, tmp: TMem64;
begin
  Result := 0;
  BASS_Data_ := User_;
  p := Buff;
  L := siz_;
  BASS_Data_^.Critical.Lock;
  while BASS_Data_^.BASS_FRAG_Order.Num > 0 do
    begin
      m64 := BASS_Data_^.BASS_FRAG_Order.Current^.Data;
      if m64.Size > L then
        begin
          CopyPtr(m64.Memory, p, L);
          inc(p, L);
          inc(Result, L);
          tmp := TMem64.Create;
          tmp.WritePtr(m64.PosAsPtr(L), m64.Size - L);
          tmp.SwapInstance(m64);
          DisposeObject(tmp);
          L := 0;
          break;
        end
      else if m64.Size > 0 then
        begin
          CopyPtr(m64.Memory, p, m64.Size);
          inc(p, m64.Size);
          inc(Result, m64.Size);
          dec(L, m64.Size);
          BASS_Data_^.BASS_FRAG_Order.Next;
        end
      else
          BASS_Data_^.BASS_FRAG_Order.Next;
    end;
  BASS_Data_^.Critical.UnLock;
end;

{ Codec name as a Pascal string. }
function CodecName(const codec: PAVCodec): string;
begin
  if (codec <> nil) and (codec^.name <> nil) then
      Result := string(AnsiString(codec^.name))
  else
      Result := '<nil>';
end;

{ Frame time in seconds relative to the stream start, or -1 when unknown. }
function FrameTimeOf(const frame: PAVFrame; const st: PAVStream): Double;
var
  ts: Int64;
  base: Double;
begin
  Result := -1;
  if (frame = nil) or (st = nil) then
      exit;
  ts := frame^.best_effort_timestamp;
  if ts = AV_NOPTS_VALUE then
      ts := frame^.pts;
  if ts = AV_NOPTS_VALUE then
      exit;
  if av_q2d(st^.time_base) <= 0 then
      exit;
  Result := ts * av_q2d(st^.time_base);
  { A stream that starts at 5 s must still play its content from 0 s. }
  if st^.start_time <> AV_NOPTS_VALUE then
    begin
      base := st^.start_time * av_q2d(st^.time_base);
      Result := Result - base;
    end;
end;

{ Allocates a BGRA AVFrame; av_image_alloc in 9.0 reports the pointer through
  data[0] and returns the buffer size. }
function AllocBGRAFrame(const W, H: Integer; var Frame: PAVFrame; var Buffer: PByte): Boolean;
var
  r: Integer;
begin
  Result := False;
  Buffer := nil;
  Frame := av_frame_alloc();
  if Frame = nil then
      exit;
  r := av_image_alloc(av_frame_data_ptr(Frame), av_frame_line_ptr(Frame), W, H, AV_PIX_FMT_BGRA, 32);
  if r <= 0 then
    begin
      av_frame_free(@Frame);
      Frame := nil;
      exit;
    end;
  Buffer := Frame^.data[0];
  if Buffer = nil then
    begin
      av_frame_free(@Frame);
      Frame := nil;
      exit;
    end;
  Frame^.format := Ord(AV_PIX_FMT_BGRA);
  Frame^.width := W;
  Frame^.height := H;
  Result := True;
end;

{ Copies the BGRA frame plane into a raster, honouring the padded line stride.

  Same defect that was fixed in Player2: the destination was addressed as
  "@Raster.Bits^[y * W * 4]", but Bits is a PRColorArray of 4-byte TRColor
  items, so the index was scaled by four again and every row was written at
  y*W*16 bytes - a heap overrun whenever FFmpeg padded the line stride.
  Address the block as bytes. }
procedure CopyBGRAFrame(const Frame: PAVFrame; const Raster: TMRaster; const W, H: Integer);
var
  y: Integer;
  src_stride: NativeInt;
  src_base, dst_base, src: PByte;
begin
  if (Frame = nil) or (Frame^.data[0] = nil) or (W <= 0) or (H <= 0) then
      exit;
  if (Frame^.height <> H) or (Frame^.width <> W) then
    begin
      DoStatus('video transform: BGRA frame %dx%d differs from the requested %dx%d',
        [Frame^.width, Frame^.height, W, H]);
      exit;
    end;

  Raster.SetSize(W, H);
  dst_base := PByte(Raster.Bits);
  if dst_base = nil then
    begin
      DoStatus('video transform: the destination raster has no memory');
      exit;
    end;

  src_stride := Frame^.linesize[0];
  src_base := PByte(Frame^.data[0]);
  if src_stride = 0 then
    begin
      DoStatus('video transform: BGRA frame has a zero line stride');
      exit;
    end;

  if src_stride = NativeInt(W) * 4 then
      CopyPtr(src_base, dst_base, NativeInt(W) * H * 4)
  else
    for y := 0 to H - 1 do
      begin
        src := src_base + NativeInt(y) * src_stride;
        CopyPtr(src, dst_base + NativeInt(y) * NativeInt(W) * 4, NativeInt(W) * 4);
      end;
end;

{---------------------- TFFMPEG_Player_Video_Transform ----------------------}

constructor TFFMPEG_Player_Video_Transform.Create(Trigger_: TFFMPEG_Player_Extract_Tool; Width_, Height_: TGeoFloat);
var
  R: TRectV2;
begin
  inherited Create;
  Trigger := Trigger_;
  FrameRGB := nil;
  FrameRGB_buffer := nil;
  FSWS_CTX := nil;
  Ready := False;

  if (Trigger.FVideoStream = nil) or (Trigger.FVideoCodecCtx = nil) then
      exit;

  if Width_ <= 0 then
      Width_ := Trigger.FVideoCodecCtx^.width;
  if Height_ <= 0 then
      Height_ := Trigger.FVideoCodecCtx^.height;

  R := FitRect(Trigger.FVideoCodecCtx^.width, Trigger.FVideoCodecCtx^.height, RectV2(0, 0, Width_, Height_));
  Width := Round(RectWidth(R));
  Height := Round(RectHeight(R));
  if (Width <= 0) or (Height <= 0) then
    begin
      DoStatus('video transform: invalid target size');
      exit;
    end;

  if not AllocBGRAFrame(Width, Height, FrameRGB, FrameRGB_buffer) then
    begin
      DoStatus('video transform: could not allocate the BGRA frame');
      exit;
    end;

  FSWS_CTX := sws_getContext(Trigger.FVideoCodecCtx^.width, Trigger.FVideoCodecCtx^.height,
    Trigger.FVideoCodecCtx^.pix_fmt,
    Width, Height, AV_PIX_FMT_BGRA,
    Integer(SWS_BILINEAR), nil, nil, nil);
  if FSWS_CTX = nil then
    begin
      DoStatus('video transform: sws_getContext failed for %dx%d', [Width, Height]);
      av_freep(@FrameRGB_buffer);
      av_frame_free(@FrameRGB);
      exit;
    end;
  Ready := True;
end;

destructor TFFMPEG_Player_Video_Transform.Destroy;
begin
  if FSWS_CTX <> nil then
      sws_freeContext(FSWS_CTX);
  if FrameRGB_buffer <> nil then
      av_freep(@FrameRGB_buffer);
  if FrameRGB <> nil then
      av_frame_free(@FrameRGB);
  FrameRGB := nil;
  FrameRGB_buffer := nil;
  FSWS_CTX := nil;
  inherited Destroy;
end;

procedure TFFMPEG_Player_Video_Transform.Transform(Input: PAVFrame; Output: TRaster; CopyFrame_: Boolean);
var
  src: PAVFrame;
  fmt: TAVPixelFormat;
begin
  if (not Ready) or (Input = nil) then
      exit;

  { Device frames cannot be scaled: take the system memory mirror. When the
    transfer fails the stream is reported as software and the decoder's own
    frame - which is in system memory in exactly that situation - is used. }
  src := Input;
  if Trigger.FGPU_Active then
    begin
      src := FFMPEG_GPU_Source_Frame(Input, Trigger.FGPU_SW_Frame, Trigger.FGPU_Pix_Fmt);
      if (src = nil) and (Trigger.FGPU_Pix_Fmt <> AV_PIX_FMT_NONE) then
        begin
          Trigger.FGPU_Active := False;
          Trigger.FGPU_Pix_Fmt := AV_PIX_FMT_NONE;
          Trigger.FGPU_Backend := 'software';
          DoStatus('player1: the hardware decoder did not engage, decoding in software');
          src := Input;
        end;
    end;
  if src = nil then
      exit;

  { The scaler was built for the decoder geometry; a frame of another size
    would be read beyond its planes. Refuse instead of corrupting memory. }
  if (src^.width <> Trigger.FVideoCodecCtx^.width) or (src^.height <> Trigger.FVideoCodecCtx^.height) then
    begin
      DoStatus('video transform: frame %dx%d differs from the scaler %dx%d',
        [src^.width, src^.height, Trigger.FVideoCodecCtx^.width, Trigger.FVideoCodecCtx^.height]);
      exit;
    end;

  { The first frame decides the real format; rebuild when it changed. }
  fmt := TAVPixelFormat(src^.format);
  if (FSWS_CTX = nil) or (fmt <> Trigger.FSWS_Src_Fmt) then
    begin
      if FSWS_CTX <> nil then
          sws_freeContext(FSWS_CTX);
      FSWS_CTX := sws_getContext(src^.width, src^.height, fmt,
        Width, Height, AV_PIX_FMT_BGRA,
        Integer(SWS_BILINEAR), nil, nil, nil);
      Trigger.FSWS_Src_Fmt := fmt;
      if FSWS_CTX = nil then
        begin
          DoStatus('video transform: sws_getContext failed for format %d', [integer(fmt)]);
          exit;
        end;
    end;

  if sws_scale(FSWS_CTX, av_frame_data_ptr(src), av_frame_line_ptr(src), 0, src^.height,
    av_frame_data_ptr(FrameRGB), av_frame_line_ptr(FrameRGB)) <> Height then
    begin
      DoStatus('video transform: sws_scale produced a short frame');
      exit;
    end;

  if CopyFrame_ then
      CopyBGRAFrame(FrameRGB, Output, Width, Height)
  else
      Output.SetWorkMemory(FrameRGB^.data[0], Width, Height);
end;

{------------------------- TFFMPEG_Audio_Transform --------------------------}

procedure TFFMPEG_Audio_Transform.TBASS_Frag_Order.DoFree(var Data: TMem64);
begin
  DisposeObjectAndNil(Data);
end;

constructor TFFMPEG_Audio_Transform.Create(Trigger_: TFFMPEG_Player_Extract_Tool);
var
  R_: integer;
  out_layout, in_layout: TAVChannelLayout;
begin
  inherited Create;
  Trigger := Trigger_;
  FSWR_CTX := nil;
  Ready := False;
  FBASS_STREAM := 0;

  if (Trigger.FAudioStream = nil) or (Trigger.FAudioCodecCtx = nil) then
    begin
      DoStatus('audio transform: no audio stream');
    end
  else
    begin
      { 9.0 has no "channels" field and no swr_alloc_set_opts; layouts are
        explicit and the pairing call is swr_alloc_set_opts2. }
      FillChar(out_layout, SizeOf(out_layout), 0);
      FillChar(in_layout, SizeOf(in_layout), 0);
      av_channel_layout_default(@out_layout, C_Out_Channels);
      if Trigger.FAudioCodecCtx^.ch_layout.nb_channels > 0 then
          av_channel_layout_copy(@in_layout, @Trigger.FAudioCodecCtx^.ch_layout)
      else
          av_channel_layout_default(@in_layout, 2);

      FSWR_CTX := swr_alloc();
      if FSWR_CTX = nil then
          DoStatus('audio transform: swr_alloc failed')
      else
        begin
          R_ := swr_alloc_set_opts2(@FSWR_CTX,
            @out_layout, AV_SAMPLE_FMT_FLT, C_Out_Rate,
            @in_layout, Trigger.FAudioCodecCtx^.sample_fmt, Trigger.FAudioCodecCtx^.sample_rate,
            0, nil);
          if R_ < 0 then
              DoStatus('audio transform: swr_alloc_set_opts2: %s', [av_err2str(R_)])
          else
            begin
              R_ := swr_init(FSWR_CTX);
              Ready := R_ >= 0;
              if not Ready then
                  DoStatus('audio transform: swr_init: %s', [av_err2str(R_)]);
            end;
          av_channel_layout_uninit(@in_layout);
          av_channel_layout_uninit(@out_layout);
        end;
    end;

  { One second of stereo float is the working buffer; it grows on demand. }
  FBuff := TMem64.Create;
  FBuff.Size := C_Bytes_Per_Second;
  FBassData.Owner := self;
  FBassData.BASS_FRAG_Order := TBASS_Frag_Order.Create;
  FBassData.Critical := TCritical.Create(ClassName + '.FBassData.Critical');

  if Bass_Available then
    begin
      if not BASS_Init(-1, C_Out_Rate, 0, {$IFDEF MSWINDOWS}0{$ELSE}nil{$ENDIF}, nil) then
        begin
          if BASS_ErrorGetCode() = BASS_ERROR_ALREADY then
              DoStatus('BASS already initialised')
          else
              DoStatus('BASS init failed (%d)', [BASS_ErrorGetCode]);
        end
      else
          DoStatus('BASS initialised');
    end
  else
      DoStatus('BASS driver not available; audio output stays silent');
end;

destructor TFFMPEG_Audio_Transform.Destroy;
begin
  if Bass_Available then
    if FBASS_STREAM > 0 then
      begin
        BASS_ChannelStop(FBASS_STREAM);
        BASS_StreamFree(FBASS_STREAM);
        FBASS_STREAM := 0;
      end;

  if FSWR_CTX <> nil then
      swr_free(@FSWR_CTX);
  DisposeObjectAndNil(FBuff);
  DisposeObjectAndNil(FBassData.BASS_FRAG_Order);
  DisposeObjectAndNil(FBassData.Critical);
  inherited Destroy;
end;

function TFFMPEG_Audio_Transform.Output_Capacity_Samples: integer;
begin
  Result := FBuff.Size div (C_Out_Channels * C_Out_Sample_Size);
  if Result < 1 then
      Result := 1;
end;

{ Converts one decoded frame into float stereo and returns the byte size.
  out_count is in samples: the old unit passed the byte size of the buffer,
  which asked swr for eight times the memory that existed. }
function TFFMPEG_Audio_Transform.Convert_To_Buffer(Input: PAVFrame): integer;
var
  cap, got, need: integer;
  p: PByte;
begin
  Result := 0;
  if (not Ready) or (Input = nil) or (Input^.nb_samples <= 0) then
      exit;

  need := swr_get_out_samples(FSWR_CTX, Input^.nb_samples);
  if need <= 0 then
      need := Input^.nb_samples;
  cap := Output_Capacity_Samples;
  if need > cap then
    begin
      FBuff.Size := need * C_Out_Channels * C_Out_Sample_Size;
      cap := Output_Capacity_Samples;
    end;

  p := FBuff.Memory;
  got := swr_convert(FSWR_CTX, @p, cap, av_frame_data_ptr(Input), Input^.nb_samples);
  if got < 0 then
    begin
      DoStatus('audio transform: swr_convert failed: %s', [av_err2str(got)]);
      exit;
    end;
  Result := got * C_Out_Channels * C_Out_Sample_Size;
end;

procedure TFFMPEG_Audio_Transform.TransformTo(Input: PAVFrame; Output: TMem64);
var
  siz: integer;
begin
  siz := Convert_To_Buffer(Input);
  if siz <= 0 then
    begin
      Output.Size := 0;
      exit;
    end;
  Output.Size := siz;
  CopyPtr(FBuff.Memory, Output.Memory, siz);
end;

function TFFMPEG_Audio_Transform.FlushFrame(Input: PAVFrame): integer;
begin
  Result := Convert_To_Buffer(Input);
  if Result > 0 then
      Flush(FBuff.Memory, Result);
end;

procedure TFFMPEG_Audio_Transform.Flush(p: PByte; siz: integer);
var
  Mem_: TMem64;
begin
  if (p = nil) or (siz <= 0) then
      exit;
  Mem_ := TMem64.Create;
  Mem_.WritePtr(p, siz);
  Mem_.Position := 0;
  FBassData.Critical.Lock;
  FBassData.BASS_FRAG_Order.Push(Mem_);
  FBassData.Critical.UnLock;
end;

procedure TFFMPEG_Audio_Transform.Flush(Mem_: TMem64);
var
  tmp: TMem64;
begin
  if (Mem_ = nil) or (Mem_.Size <= 0) then
      exit;
  tmp := TMem64.Create;
  tmp.SwapInstance(Mem_);
  FBassData.Critical.Lock;
  FBassData.BASS_FRAG_Order.Push(tmp);
  FBassData.Critical.UnLock;
end;

procedure TFFMPEG_Audio_Transform.Clear;
begin
  FBassData.Critical.Lock;
  FBassData.BASS_FRAG_Order.Clear;
  FBassData.Critical.UnLock;
end;

function TFFMPEG_Audio_Transform.Prepare: Boolean;
begin
  Result := False;
  if not Ready then
      exit;
  if not Bass_Available then
      exit;
  if FBASS_STREAM > 0 then
      exit(True);

  FBASS_STREAM := BASS_StreamCreate(C_Out_Rate, C_Out_Channels, BASS_SAMPLE_FLOAT, DO_BASS_STREAMPROC, @FBassData);
  Result := FBASS_STREAM > 0;
  if not Result then
      DoStatus('BASS_StreamCreate failed (%d)', [BASS_ErrorGetCode]);
end;

function TFFMPEG_Audio_Transform.Play(restart_: Boolean): Boolean;
begin
  Result := False;
  if not Ready then
      exit;
  if not Bass_Available then
      exit;
  if FBASS_STREAM <= 0 then
      exit;
  if BASS_ChannelIsActive(FBASS_STREAM) = BASS_ACTIVE_STOPPED then
      Result := BASS_ChannelPlay(FBASS_STREAM, restart_);
end;

procedure TFFMPEG_Audio_Transform.Stop;
begin
  if not Ready then
      exit;
  if not Bass_Available then
      exit;
  if FBASS_STREAM > 0 then
      BASS_ChannelStop(FBASS_STREAM);
  Clear;
end;

function TFFMPEG_Audio_Transform.isPrepare: Boolean;
begin
  Result := (Ready and Bass_Available and (FBASS_STREAM > 0));
end;

function TFFMPEG_Audio_Transform.isPlaying: Boolean;
begin
  Result := (Ready and Bass_Available and (FBASS_STREAM > 0) and
    (BASS_ChannelIsActive(FBASS_STREAM) in [BASS_ACTIVE_PLAYING, BASS_ACTIVE_STALLED]));
end;

function TFFMPEG_Audio_Transform.isWaiting: Boolean;
begin
  Result := (Ready and Bass_Available and (FBASS_STREAM > 0) and
    (BASS_ChannelIsActive(FBASS_STREAM) = BASS_ACTIVE_STALLED));
end;

function TFFMPEG_Audio_Transform.Played_Seconds: Double;
begin
  Result := 0;
  if (not Ready) or (not Bass_Available) or (FBASS_STREAM <= 0) then
      exit;
  Result := BASS_ChannelGetPosition(FBASS_STREAM, BASS_POS_BYTE) / C_Bytes_Per_Second;
end;

{------------------------ TFFMPEG_Player_Sync_Tool --------------------------}

procedure TFFMPEG_Player_Sync_Tool.TRaster_Frag_Order.DoFree(var Data: TRaster_Frag);
begin
  DisposeObjectAndNil(Data.VideoData);
end;

procedure TFFMPEG_Player_Sync_Tool.TAudio_Frag_Order.DoFree(var Data: TAudio_Frag);
begin
  DisposeObjectAndNil(Data.AudioData);
end;

procedure TFFMPEG_Player_Sync_Tool.SetRealTimeMode(const Value: Boolean);
begin
  FRealTimeMode := Value;
  AudioTrans.Stop;
  if FRealTimeMode then
    begin
      Raster_Frag_Order.Clear;
      Audio_Frag_Order.Clear;
    end;
  FStarted := False;
end;

constructor TFFMPEG_Player_Sync_Tool.Create(Player_: TFFMPEG_Player_Extract_Tool; Width_, Height_: TGeoFloat);
begin
  inherited Create;
  Player := Player_;

  TrackerSeedTime := 0;
  AudioDelay := 0;
  { A video-only or audio-only file used to crash the constructor here. }
  if Player.FAudioStream <> nil then
    with Player.FAudioStream^.time_base do
      if den <> 0 then
          ATB := Num / den
      else
          ATB := 0
  else
      ATB := 0;
  if Player.FVideoStream <> nil then
    with Player.FVideoStream^.time_base do
      if den <> 0 then
          VTB := Num / den
      else
          VTB := 0
  else
      VTB := 0;

  FStarted := False;
  FStartWall := 0;
  FVideoBasePTS := 0;
  FAudioBasePTS := 0;
  FAudioClock := False;
  FLastMaster := 0;
  FDroppedVideo := 0;
  FDroppedAudio := 0;

  Raster_Frag_Order := TRaster_Frag_Order.Create;
  Audio_Frag_Order := TAudio_Frag_Order.Create;
  VideoTrans := TFFMPEG_Player_Video_Transform.Create(Player, Width_, Height_);
  AudioTrans := TFFMPEG_Audio_Transform.Create(Player);
  if AudioTrans.Ready then
      AudioTrans.Prepare;
  FRealTimeMode := False;
end;

destructor TFFMPEG_Player_Sync_Tool.Destroy;
begin
  DisposeObjectAndNil(AudioTrans);
  DisposeObjectAndNil(VideoTrans);
  DisposeObjectAndNil(Audio_Frag_Order);
  DisposeObjectAndNil(Raster_Frag_Order);
  inherited Destroy;
end;

function TFFMPEG_Player_Sync_Tool.Frame_PTS(F_: PAVFrame): Double;
begin
  Result := FrameTimeOf(F_, Player.FVideoStream);
  if Result < 0 then
    begin
      { Fall back to the audio stream base only to keep an unknown time from
        becoming 0; the caller can still see a -1 before clamping. }
      Result := 0;
    end;
end;

procedure TFFMPEG_Player_Sync_Tool.ProcessVideo(F_: PAVFrame);
var
  VF: TRaster_Frag;
begin
  if not VideoTrans.Ready then
      exit;
  VF.PTS := FrameTimeOf(F_, Player.FVideoStream);
  if VF.PTS < 0 then
      VF.PTS := Player.Current_VideoStream_Time;
  VF.VideoData := NewRaster();
  VideoTrans.Transform(F_, VF.VideoData, True);
  Raster_Frag_Order.Push(VF);
end;

procedure TFFMPEG_Player_Sync_Tool.ProcessAudio(F_: PAVFrame);
var
  AF: TAudio_Frag;
  t: Double;
begin
  if not AudioTrans.Ready then
      exit;
  if FRealTimeMode then
      exit; // live video only, as documented

  t := FrameTimeOf(F_, Player.FAudioStream);
  if t < 0 then
      t := Player.Current_AudioStream_Time;

  if AudioTrans.isPlaying then
    begin
      { Keep the buffer bounded: if decoding is far ahead of what the sound
        card plays, a fragment that is already MaxAudioLead early is dropped. }
      if (FStarted) and (t > FLastMaster + C_Max_Audio_Lead) then
        begin
          inc(FDroppedAudio);
          exit;
        end;
      AudioTrans.FlushFrame(F_);
    end
  else
    begin
      AF.PTS := t;
      AF.AudioData := TMem64.Create;
      AudioTrans.TransformTo(F_, AF.AudioData);
      Audio_Frag_Order.Push(AF);
    end;
end;

procedure TFFMPEG_Player_Sync_Tool.FixedAudioSync(AudioDelay_: Double);
begin
  AudioTrans.Stop;
  AudioDelay := AudioDelay_;
  { A new alignment is needed the next time playback starts. }
  FStarted := False;
end;

{ Chooses the audio fragment that corresponds to the first shown video frame.
  Fragments before it are dropped; the first kept fragment defines AudioBasePTS
  and the sound clock origin. }
procedure TFFMPEG_Player_Sync_Tool.StartPlayback;
var
  start_at: Double;
begin
  FVideoBasePTS := Raster_Frag_Order.Current^.Data.PTS;
  FStartWall := GetTimeTick;
  TrackerSeedTime := FStartWall;
  FStarted := True;
  FAudioClock := False;

  if (not AudioTrans.Ready) or (not AudioTrans.isPrepare) then
      exit;

  start_at := FVideoBasePTS + AudioDelay;
  while (Audio_Frag_Order.Num > 0) and
    (Audio_Frag_Order.Current^.Data.PTS + C_Start_Tolerance < start_at) do
      Audio_Frag_Order.Next;

  if Audio_Frag_Order.Num <= 0 then
      exit;

  FAudioBasePTS := Audio_Frag_Order.Current^.Data.PTS;
  AudioTrans.Clear;
  if AudioTrans.Play(False) then
      FAudioClock := True
  else
      DoStatus('audio start failed (%d)', [BASS_ErrorGetCode]);
end;

function TFFMPEG_Player_Sync_Tool.Master_Time: Double;
begin
  if FRealTimeMode then
      exit(FVideoBasePTS + (GetTimeTick - FStartWall) * 0.001);

  if FAudioClock and AudioTrans.isPlaying then
      { The sound card is the clock, so it cannot drift away from itself. }
      Result := FAudioBasePTS + AudioTrans.Played_Seconds
  else
      Result := FVideoBasePTS + (GetTimeTick - FStartWall) * 0.001;
  FLastMaster := Result;
end;

function TFFMPEG_Player_Sync_Tool.Update(raster: TRaster): Boolean;
var
  curr: Double;
begin
  Result := False;
  if Raster_Frag_Order.Num < 1 then
      exit;

  if FRealTimeMode then
    begin
      raster.SwapInstance(Raster_Frag_Order.Current^.Data.VideoData);
      Raster_Frag_Order.Clear;
      exit(True);
    end;

  if not FStarted then
    begin
      StartPlayback();
      if not FStarted then
          exit;
    end;

  { Fragments collected before playback started are handed to the sound card
    now, in order. }
  if AudioTrans.isPlaying then
    while Audio_Frag_Order.Num > 0 do
      begin
        AudioTrans.Flush(Audio_Frag_Order.Current^.Data.AudioData);
        Audio_Frag_Order.Next;
      end;

  curr := Master_Time();
  FLastMaster := curr;

  { Late frames are discarded while something newer is waiting; delivering
    them one per call is what made the picture walk behind. }
  while (Raster_Frag_Order.Num > 1) and
    (Raster_Frag_Order.Current^.Data.PTS < curr - C_Late_Drop) do
    begin
      Raster_Frag_Order.Next;
      inc(FDroppedVideo);
    end;

  if Raster_Frag_Order.Current^.Data.PTS <= curr + 0.005 then
    begin
      raster.SwapInstance(Raster_Frag_Order.Current^.Data.VideoData);
      Raster_Frag_Order.Next;
      Result := True;
    end;
end;

{--------------------- TFFMPEG_Player_Extract_Tool --------------------------}

constructor TFFMPEG_Player_Extract_Tool.Create(const URL_: TPascalString);
begin
  inherited Create;
  OnVideo := nil;
  OnAudio := nil;
  Enabled_Video := True;
  Enabled_Audio := True;
  FDraining := False;
  FPendingVideo := False;
  FPendingAudio := False;
  FGPU_Requested := FFMPEG_GPU_Default;
  FGPU_Active := False;
  FGPU_Backend := 'software';
  FGPU_Pix_Fmt := AV_PIX_FMT_NONE;
  FGPU_Device_Type := GPU_No_Device;
  Ready := OpenURL(URL_);
end;

destructor TFFMPEG_Player_Extract_Tool.Destroy;
begin
  Close;
  inherited Destroy;
end;

function TFFMPEG_Player_Extract_Tool.OpenURL(const URL_: TPascalString): Boolean;
var
  AV_Options: PPAVDictionary;
  tmp: Pointer;
  i, r: integer;
  av_st: PAVStream;
  par: PAVCodecParameters;
  { FFmpeg on Windows takes a char* path as UTF-8; the ANSI accessor of
    TPascalString emits the system code page, which turns every non ASCII path
    into an EINVAL open failure. The path goes out as UTF-8. }
  p_buff: UTF8String;
  p: PAnsiChar;
  h: TFFMPEG_GPU_Decoder_Handle;
begin
  Result := False;
  { Reopening used to overwrite every pointer without closing the previous
    file, losing the handle and leaking the contexts. }
  Close;
  FURL := URL_;

  AV_Options := nil;
  p_buff := UTF8String(URL_.Text);
  p := PAnsiChar(p_buff);
  try
      try
          tmp := TPascalString(umlIntToStr(8 * 1024 * 1024)).BuildAnsiChar;
          av_dict_set(@AV_Options, 'buffer_size', tmp, 0);
          TPascalString.FreeAnsiChar(tmp);
          av_dict_set(@AV_Options, 'stimeout', '6000000', 0);
          av_dict_set(@AV_Options, 'max_delay', '50000000', 0);
          av_dict_set(@AV_Options, 'thread_queue_size', '1024', 0);
          av_dict_set(@AV_Options, 'rtsp_flags', '+prefer_tcp', 0);
          av_dict_set(@AV_Options, 'rtsp_transport', '+tcp', 0);

          r := avformat_open_input(@FFormatCtx, PAnsiChar(p), nil, @AV_Options);
          if AV_Options <> nil then
            begin
              av_dict_free(@AV_Options);
              AV_Options := nil;
            end;
          if r <> 0 then
            begin
              DoStatus('could not open source file %s: %s', [URL_.Text, av_err2str(r)]);
              exit;
            end;

          if avformat_find_stream_info(FFormatCtx, nil) < 0 then
            begin
              DoStatus('could not find stream information %s', [URL_.Text]);
              exit;
            end;

          if IsConsole then
              av_dump_format(FFormatCtx, 0, PAnsiChar(p), 0);

          for i := 0 to FFormatCtx^.nb_streams - 1 do
            begin
              av_st := av_stream_get(FFormatCtx, i);
              if av_st = nil then
                  continue;
              par := av_st^.codecpar;
              if par = nil then
                  continue;
              if (par^.codec_type = AVMEDIA_TYPE_VIDEO) and (FVideoStream = nil) then
                begin
                  FVideoStreamIndex := i;
                  FVideoStream := av_st;
                end
              else if (par^.codec_type = AVMEDIA_TYPE_AUDIO) and (FAudioStream = nil) then
                begin
                  FAudioStreamIndex := i;
                  FAudioStream := av_st;
                end;
              if (FVideoStream <> nil) and (FAudioStream <> nil) then
                  break;
            end;

          if FVideoStream <> nil then
            begin
              par := FVideoStream^.codecpar;
              FVideoCodec := avcodec_find_decoder(par^.codec_id);
              if FVideoCodec = nil then
                begin
                  DoStatus('video decoder not found (id %d)', [integer(par^.codec_id)]);
                  exit;
                end;

              { Hardware first when the switch is on. A failed attempt leaves
                every field alone, so the software branch below is unchanged. }
              if FGPU_Requested then
                begin
                  h := Default(TFFMPEG_GPU_Decoder_Handle);
                  if FFMPEG_GPU_Open_Decoder_Any(FVideoCodec, par, h) then
                    begin
                      FVideoCodec := h.Codec;
                      FVideoCodecCtx := h.Context;
                      FGPU_Device_Ref := h.Device_Ref;
                      FGPU_Device_Type := h.Device_Type;
                      FGPU_Pix_Fmt := h.Pix_Fmt;
                      FGPU_Backend := h.Backend;
                      FGPU_Active := True;
                      DoStatus('player1: video decoding through %s', [h.Backend]);
                    end;
                end;

              if FVideoCodecCtx = nil then
                begin
                  FVideoCodecCtx := avcodec_alloc_context3(FVideoCodec);
                  if FVideoCodecCtx = nil then
                    begin
                      DoStatus('avcodec_alloc_context3 failed for video');
                      exit;
                    end;
                  r := avcodec_parameters_to_context(FVideoCodecCtx, par);
                  if r < 0 then
                    begin
                      DoStatus('video parameters_to_context failed: %s', [av_err2str(r)]);
                      exit;
                    end;
                  r := avcodec_open2(FVideoCodecCtx, FVideoCodec, nil);
                  if r < 0 then
                    begin
                      DoStatus('could not open %s: %s', [CodecName(FVideoCodec), av_err2str(r)]);
                      exit;
                    end;
                end;
              Width := FVideoCodecCtx^.width;
              Height := FVideoCodecCtx^.height;
            end;

          if FAudioStream <> nil then
            begin
              par := FAudioStream^.codecpar;
              FAudioCodec := avcodec_find_decoder(par^.codec_id);
              if FAudioCodec = nil then
                  DoStatus('audio decoder not found (id %d)', [integer(par^.codec_id)])
              else
                begin
                  FAudioCodecCtx := avcodec_alloc_context3(FAudioCodec);
                  if FAudioCodecCtx = nil then
                      DoStatus('avcodec_alloc_context3 failed for audio')
                  else
                    begin
                      r := avcodec_parameters_to_context(FAudioCodecCtx, par);
                      if r < 0 then
                          DoStatus('audio parameters_to_context failed: %s', [av_err2str(r)])
                      else
                        begin
                          r := avcodec_open2(FAudioCodecCtx, FAudioCodec, nil);
                          if r < 0 then
                              DoStatus('could not open %s: %s', [CodecName(FAudioCodec), av_err2str(r)]);
                        end;
                    end;
                end;
            end;

          if (FVideoCodecCtx = nil) and (FAudioCodecCtx = nil) then
            begin
              DoStatus('no decodable stream in %s', [URL_.Text]);
              exit;
            end;

          FVideoFrame := av_frame_alloc();
          FAudioFrame := av_frame_alloc();
          FPacket := av_packet_alloc();
          if (FVideoFrame = nil) or (FAudioFrame = nil) or (FPacket = nil) then
            begin
              DoStatus('could not allocate packet or frames');
              exit;
            end;

          Current_VideoStream_Time := 0;
          Current_AudioStream_Time := 0;
          Current_Video_Frame := 0;
          Current_Audio_Frame := 0;
          Current_Video_Packet_Num := 0;
          Current_Audio_Packet_Num := 0;
          FDraining := False;
          FPendingVideo := False;
          FPendingAudio := False;
          FSentEOF_Video := False;
          FSentEOF_Audio := False;
          FVideoDrained := False;
          FAudioDrained := False;
          Ready := True;
          Result := True;
      except
          on e: Exception do
            begin
              DoStatus('exception while opening %s: %s', [URL_.Text, e.Message]);
              Result := False;
            end;
      end;
  finally
      { p_buff is a managed local, released by the compiler. }
      if AV_Options <> nil then
          av_dict_free(@AV_Options);
  end;
end;

function TFFMPEG_Player_Extract_Tool.FrameTime(F_: PAVFrame; ST: PAVStream): Double;
begin
  Result := FrameTimeOf(F_, ST);
end;

function TFFMPEG_Player_Extract_Tool.VideoFrameTime(F_: PAVFrame): Double;
var
  psf: Double;
begin
  Result := FrameTimeOf(F_, FVideoStream);
  if Result >= 0 then
      exit;
  { Current_Video_Frame is already counted for this picture, so the series
    starts at 1/psf: frame n lands at n/psf, and the last frame of a 50 frame
    25 fps stream lands at 2.000 s - the same convention Player2 uses. }
  psf := CurrentVideoStream_PerSecond_Frame();
  if psf > 0 then
      Result := Current_Video_Frame / psf
  else
      Result := 0;
  if IsNan(Result) then
      Result := 0;
end;

function TFFMPEG_Player_Extract_Tool.Publish_Video: TDecode_State;
var
  t: Double;
begin
  inc(Current_Video_Frame);
  t := VideoFrameTime(FVideoFrame);
  { Always assign: leaving the previous value behind is what made every
    timestamp-less frame look like it belonged to time zero. }
  Current_VideoStream_Time := t;
  if Assigned(OnVideo) then
    try
        OnVideo(self, FVideoFrame);
    except
        on e: Exception do
            DoStatus('OnVideo handler raised: %s', [e.Message]);
    end;
  Result := dsVideo;
end;

function TFFMPEG_Player_Extract_Tool.Publish_Audio: TDecode_State;
var
  t: Double;
begin
  inc(Current_Audio_Frame);
  t := FrameTime(FAudioFrame, FAudioStream);
  if t >= 0 then
      Current_AudioStream_Time := t;
  if Assigned(OnAudio) then
    try
        OnAudio(self, FAudioFrame);
    except
        on e: Exception do
            DoStatus('OnAudio handler raised: %s', [e.Message]);
    end;
  Result := dsAudio;
end;

function TFFMPEG_Player_Extract_Tool.Receive_Video(Fire_Event: Boolean): TDecode_State;
var
  r: integer;
begin
  Result := dsIgnore;
  if (FVideoCodecCtx = nil) or (FVideoFrame = nil) or FVideoDrained then
      exit;
  r := avcodec_receive_frame(FVideoCodecCtx, FVideoFrame);
  case r of
    0: if Fire_Event then
          Result := Publish_Video
      else
        begin
          inc(Current_Video_Frame);
          { One assignment through the same helper as Publish_Video: the two
            branches used to compute the time twice and could drift apart. }
          Current_VideoStream_Time := VideoFrameTime(FVideoFrame);
          Result := dsVideo;
        end;
    AVERROR_EAGAIN: ;
    AVERROR_EOF: FVideoDrained := True;
    else DoStatus('video receive_frame failed: %s', [av_err2str(r)]);
  end;
end;

function TFFMPEG_Player_Extract_Tool.Receive_Audio(Fire_Event: Boolean): TDecode_State;
var
  r: integer;
begin
  Result := dsIgnore;
  if (FAudioCodecCtx = nil) or (FAudioFrame = nil) or FAudioDrained then
      exit;
  r := avcodec_receive_frame(FAudioCodecCtx, FAudioFrame);
  case r of
    0: if Fire_Event then
          Result := Publish_Audio
      else
        begin
          inc(Current_Audio_Frame);
          if FrameTime(FAudioFrame, FAudioStream) >= 0 then
              Current_AudioStream_Time := FrameTime(FAudioFrame, FAudioStream);
          Result := dsAudio;
        end;
    AVERROR_EAGAIN: ;
    AVERROR_EOF: FAudioDrained := True;
    else DoStatus('audio receive_frame failed: %s', [av_err2str(r)]);
  end;
end;

function TFFMPEG_Player_Extract_Tool.ReadFrameInternal(Fire_Event: Boolean): TDecode_State;
var
  r: integer;
begin
  Result := dsError;
  if (FFormatCtx = nil) or (FPacket = nil) then
      exit;

  while True do
    begin
      { Poll both decoders first: one packet can carry several frames, and the
        old loop returned only the last one, leaving the rest stuck. }
      Result := Receive_Video(Fire_Event);
      if Result = dsVideo then
          exit;
      Result := Receive_Audio(Fire_Event);
      if Result = dsAudio then
          exit;

      if FDraining then
        begin
          if (FVideoDrained or (FVideoCodecCtx = nil) or (not Enabled_Video)) and
            (FAudioDrained or (FAudioCodecCtx = nil) or (not Enabled_Audio)) then
              exit(dsError);
          { A decoder still holds output but the loop above found none: that
            can only happen when it was just flushed; end as well. }
          exit(dsError);
        end;

      r := av_read_frame(FFormatCtx, FPacket);
      if r < 0 then
        begin
          if r <> AVERROR_EOF then
              DoStatus('av_read_frame failed: %s', [av_err2str(r)]);
          FDraining := True;
          if (FVideoCodecCtx <> nil) and Enabled_Video and (not FSentEOF_Video) then
            begin
              FSentEOF_Video := True;
              avcodec_send_packet(FVideoCodecCtx, nil);
            end;
          if (FAudioCodecCtx <> nil) and Enabled_Audio and (not FSentEOF_Audio) then
            begin
              FSentEOF_Audio := True;
              avcodec_send_packet(FAudioCodecCtx, nil);
            end;
          continue;
        end;

      if (FPacket^.stream_index = FVideoStreamIndex) and (FVideoCodecCtx <> nil) then
        begin
          inc(Current_Video_Packet_Num);
          if Enabled_Video then
              r := avcodec_send_packet(FVideoCodecCtx, FPacket)
          else
              r := 0;
        end
      else if (FPacket^.stream_index = FAudioStreamIndex) and (FAudioCodecCtx <> nil) then
        begin
          inc(Current_Audio_Packet_Num);
          if Enabled_Audio then
              r := avcodec_send_packet(FAudioCodecCtx, FPacket)
          else
              r := 0;
        end
      else
        begin
          av_packet_unref(FPacket);
          continue;
        end;

      av_packet_unref(FPacket);
      if (r < 0) and (r <> AVERROR_EAGAIN) then
          DoStatus('send_packet failed: %s', [av_err2str(r)]);
    end;
end;

function TFFMPEG_Player_Extract_Tool.ReadFrameAndDecode(): TDecode_State;
begin
  try
      { A frame kept by Seek's pre-roll is delivered first. }
      if FPendingVideo then
        begin
          FPendingVideo := False;
          exit(Publish_Video);
        end;
      if FPendingAudio then
        begin
          FPendingAudio := False;
          exit(Publish_Audio);
        end;
      Result := ReadFrameInternal(True);
  except
      on e: Exception do
        begin
          DoStatus('read exception: %s', [e.Message]);
          Result := dsError;
        end;
  end;
end;

procedure TFFMPEG_Player_Extract_Tool.Close;
begin
  if FVideoCodecCtx <> nil then
      avcodec_free_context(@FVideoCodecCtx);
  if FAudioCodecCtx <> nil then
      avcodec_free_context(@FAudioCodecCtx);
  if FVideoFrame <> nil then
      av_frame_free(@FVideoFrame);
  if FGPU_SW_Frame <> nil then
      av_frame_free(@FGPU_SW_Frame);
  if FGPU_Device_Ref <> nil then
      av_buffer_unref(@FGPU_Device_Ref);
  if FAudioFrame <> nil then
      av_frame_free(@FAudioFrame);
  if FPacket <> nil then
      av_packet_free(@FPacket);
  if FFormatCtx <> nil then
      avformat_close_input(@FFormatCtx);

  FFormatCtx := nil;
  FVideoCodecCtx := nil;
  FAudioCodecCtx := nil;
  FVideoCodec := nil;
  FAudioCodec := nil;
  FVideoFrame := nil;
  FAudioFrame := nil;
  FPacket := nil;
  FVideoStreamIndex := -1;
  FAudioStreamIndex := -1;
  FVideoStream := nil;
  FAudioStream := nil;
  Width := 0;
  Height := 0;
  Current_VideoStream_Time := 0;
  Current_AudioStream_Time := 0;
  Current_Video_Frame := 0;
  Current_Audio_Frame := 0;
  Current_Video_Packet_Num := 0;
  Current_Audio_Packet_Num := 0;
  FDraining := False;
  FPendingVideo := False;
  FPendingAudio := False;
  FSentEOF_Video := False;
  FSentEOF_Audio := False;
  FVideoDrained := False;
  FAudioDrained := False;
  FGPU_Active := False;
  FGPU_Backend := 'software';
  FGPU_Pix_Fmt := AV_PIX_FMT_NONE;
  FGPU_Device_Type := GPU_No_Device;
  FGPU_SW_Frame := nil;
  FGPU_Device_Ref := nil;
  FSWS_Src_Fmt := AV_PIX_FMT_NONE;
  Ready := False;
end;

procedure TFFMPEG_Player_Extract_Tool.Seek(second: Double);
var
  ts: Int64;
  r: integer;
  target, t: Double;
  st: TDecode_State;
begin
  if FFormatCtx = nil then
      exit;

  if second <= 0 then
    begin
      { Zero is reached by reopening: decoders, queue and counters all reset. }
      Ready := OpenURL(FURL);
      exit;
    end;

  if FVideoStream <> nil then
      ts := Round(second / av_q2d(FVideoStream^.time_base))
  else
      ts := Round(second * AV_TIME_BASE);

  if FVideoStream <> nil then
      r := av_seek_frame(FFormatCtx, FVideoStreamIndex, ts, AVSEEK_FLAG_BACKWARD)
  else
      r := av_seek_frame(FFormatCtx, -1, ts, AVSEEK_FLAG_BACKWARD);
  if r < 0 then
    begin
      DoStatus('seek to %.3f s failed: %s', [second, av_err2str(r)]);
      exit;
    end;

  if FVideoCodecCtx <> nil then
      avcodec_flush_buffers(FVideoCodecCtx);
  if FAudioCodecCtx <> nil then
      avcodec_flush_buffers(FAudioCodecCtx);
  if FPacket <> nil then
      av_packet_unref(FPacket);
  FDraining := False;
  FSentEOF_Video := False;
  FSentEOF_Audio := False;
  FVideoDrained := False;
  FAudioDrained := False;
  FPendingVideo := False;
  FPendingAudio := False;
  Current_VideoStream_Time := second;
  Current_AudioStream_Time := second;
  if FVideoStream <> nil then
      Current_Video_Frame := Round(second * CurrentVideoStream_PerSecond_Frame());
  if FAudioStream <> nil then
      Current_Audio_Frame := Round(second * CurrentAudioStream_PerSecond_Frame());

  { Walk to the target; the frame that crosses it is kept for the next call. }
  while not FDraining do
    begin
      st := ReadFrameInternal(False);
      if st = dsError then
          break;
      if FVideoStream <> nil then
          t := Current_VideoStream_Time
      else
          t := Current_AudioStream_Time;
      target := t;
      if target + 0.0001 >= second then
        begin
          if FVideoStream <> nil then
              FPendingVideo := True
          else
              FPendingAudio := True;
          break;
        end;
    end;
end;

function TFFMPEG_Player_Extract_Tool.VideoTotal: Double;
var
  d: Double;
begin
  Result := 0;
  if FFormatCtx = nil then
      exit;
  if FFormatCtx^.duration <> AV_NOPTS_VALUE then
    begin
      Result := umlMax(FFormatCtx^.duration / AV_TIME_BASE, 0);
      if IsNan(Result) then
          Result := 0;
      if Result > 0 then
          exit;
    end;
  { Containerless or sliced sources can carry the duration only on the stream.
    Read it directly instead of calling CurrentVideoStream_Total_Frame, which
    itself asks VideoTotal - that would recurse. A raw elementary stream has
    neither, so the answer stays 0 (ffprobe reports the same), and the caller
    must treat 0 as "unknown", not as "empty". }
  if (FVideoStream <> nil) and (FVideoStream^.duration <> AV_NOPTS_VALUE) then
    begin
      d := FVideoStream^.duration * av_q2d(FVideoStream^.time_base);
      Result := umlMax(d, 0);
      if IsNan(Result) then
          Result := 0;
    end;
end;

function TFFMPEG_Player_Extract_Tool.CurrentVideoStream_Total_Frame: Int64;
var
  d, psf: Double;
begin
  Result := 0;
  if FVideoStream = nil then
      exit;
  Result := FVideoStream^.nb_frames;
  if Result > 0 then
      exit;
  psf := CurrentVideoStream_PerSecond_Frame();
  if FVideoStream^.duration <> AV_NOPTS_VALUE then
      d := FVideoStream^.duration * av_q2d(FVideoStream^.time_base)
  else
      d := VideoTotal;
  if (d > 0) and (psf > 0) then
      Result := Round(d * psf);
end;

function TFFMPEG_Player_Extract_Tool.CurrentVideoStream_PerSecond_Frame(): Double;
var
  r: Double;
begin
  Result := 0;
  if FVideoStream = nil then
      exit;
  with FVideoStream^.r_frame_rate do
    if (num > 0) and (den > 0) then
        r := num / den
    else
        r := 0;
  if (r <= 0) or (r > 1000) then
    with FVideoStream^.avg_frame_rate do
      if (num > 0) and (den > 0) then
          r := num / den;
  { Raw .264/.265 has no container to describe it, so the demuxer fills
    r_frame_rate from the field rate and reports twice the real frame rate
    (25 fps content shows 50). avg_frame_rate, measured over the stream, is
    the truth in that case - the same rule Z.FFMPEG.Reader and Player2 use. }
  if (r > 0) and (FVideoStream^.duration = AV_NOPTS_VALUE) and
    (FVideoStream^.nb_frames <= 0) and
    (FVideoStream^.avg_frame_rate.num > 0) and (FVideoStream^.avg_frame_rate.den > 0) then
    if (FVideoStream^.avg_frame_rate.num / FVideoStream^.avg_frame_rate.den) * 1.5 < r then
        r := FVideoStream^.avg_frame_rate.num / FVideoStream^.avg_frame_rate.den;
  Result := umlMax(r, 0);
  if IsNan(Result) then
      Result := 0;
end;

function TFFMPEG_Player_Extract_Tool.CurrentVideoStream_PerSecond_FrameRound(): integer;
begin
  Result := Round(CurrentVideoStream_PerSecond_Frame());
end;

function TFFMPEG_Player_Extract_Tool.AudioTotal: Double;
begin
  Result := 0;
  if (FFormatCtx = nil) or (FFormatCtx^.duration = AV_NOPTS_VALUE) then
      exit;
  Result := umlMax(FFormatCtx^.duration / AV_TIME_BASE, 0);
  if IsNan(Result) then
      Result := 0;
end;

function TFFMPEG_Player_Extract_Tool.CurrentAudioStream_Total_Frame: Int64;
var
  d, psf: Double;
begin
  Result := 0;
  if FAudioStream = nil then
      exit;
  Result := FAudioStream^.nb_frames;
  if Result > 0 then
      exit;
  psf := CurrentAudioStream_PerSecond_Frame();
  if FAudioStream^.duration <> AV_NOPTS_VALUE then
      d := FAudioStream^.duration * av_q2d(FAudioStream^.time_base)
  else
      d := AudioTotal;
  if (d > 0) and (psf > 0) then
      Result := Round(d * psf);
end;

function TFFMPEG_Player_Extract_Tool.CurrentAudioStream_PerSecond_Frame(): Double;
begin
  Result := 0;
  if FAudioStream = nil then
      exit;
  if (FAudioCodecCtx <> nil) and (FAudioCodecCtx^.sample_rate > 0) then
      Result := FAudioCodecCtx^.sample_rate
  else
    with FAudioStream^.r_frame_rate do
      if (num > 0) and (den > 0) then
          Result := num / den;
  if IsNan(Result) then
      Result := 0;
end;

function TFFMPEG_Player_Extract_Tool.CurrentAudioStream_PerSecond_FrameRound(): integer;
begin
  Result := Round(CurrentAudioStream_PerSecond_Frame());
end;

end.
