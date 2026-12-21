unit Z.FFMPEG.Player2;

{ ****************************************************************************** }
{ * FFmpeg player, multi stream variant                                        * }
{ ****************************************************************************** }
(*
 * Every video/audio stream of the container is decoded into one pool; the
 * caller picks which stream feeds the picture and which the sound
 * (Set_Codec_Stream), Process() queues the frames and Update() paces them.
 *
 * The public surface is unchanged from the 4.0 version. The changes are the
 * ones the old code needed, listed here and repeated at their site:
 *
 *  1. AVStream has no codec context in 8.0+. Each stream owns one
 *     (alloc + parameters_to_context + free) and its own AVFrame.
 *  2. avpicture_* are gone; BGRA frames come from av_image_alloc (9.0 returns
 *     the size and reports the pointer through data[0]).
 *  3. Video geometry is per stream (Out_Width/Out_Height). The old class-wide
 *     Width/Height were overwritten by the last video stream.
 *  4. swr uses av_channel_layout_* + swr_alloc_set_opts2, and its out_count is
 *     expressed in samples. The old code passed the byte size of the buffer,
 *     i.e. asked for eight times the memory that existed.
 *  5. The sync model is replaced. The old one calibrated once, then timed the
 *     picture with a wall clock while the sound ran on the sound card, and
 *     flushed the whole audio queue on every Update - drift was structural.
 *     Now the sound card is the master clock while audio plays, the wall clock
 *     is anchored at the first shown frame otherwise, playback start aligns the
 *     audio queue to the first frame, and late frames are dropped.
 *  6. Audio is fed forward only while playing and never more than MaxAudioLead
 *     ahead of the master; an empty queue no longer blocks the picture.
 *  7. Stream switching resets the clock but never clears the other queue (the
 *     old audio switch threw the video queue away).
 *  8. Auto_Write_Serialized serializes a copy: the old code recycled the memory
 *     of the raster it had just queued, so the fragment shown later was empty.
 *  9. ReadAndDecodeFrame polls every enabled decoder before reading a packet,
 *     so the extra frames of one packet are not lost; EAGAIN no longer recurses
 *     and EOF drains instead of flushing and continuing.
 * 10. Close frees contexts, frames and the packet and resets Ready; OpenURL
 *     closes the previous file and releases the option dictionary.
 * 11. Info functions survive a closed player; counts fall back to duration x PSF.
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

  TCodec_Stream_ = record
    CodecContext: PAVCodecContext;
    Codec: PAVCodec;
    StreamIndex: integer;
    Stream: PAVStream;
    SWS_CTX: PSwsContext;
    FrameRGB: PAVFrame;
    FrameRGB_buffer: PByte;
    SWR_CTX: PSwrContext;
    Frame: PAVFrame;
    TB: Double;
    // additive state
    Out_Width, Out_Height: integer; // BGRA target geometry of this stream
    Last_Time: Double;              // seconds of the frame currently in Frame
    Frame_Num: Int64;               // video frames decoded since the file was opened
    Sent_EOF, Drained: Boolean;
    { Hardware decoding, the same shape as in the reader and the extract tool:
      the device the context was opened on, the device pixel format, the
      system memory mirror the frames are downloaded into, and the format the
      scaler was last built for. A decoder that opens on a device and then
      decodes in software changes the last one at the first frame. }
    GPU_Active: Boolean;
    GPU_Pix_Fmt: TAVPixelFormat;
    GPU_Device_Type: integer;
    GPU_Backend: string;
    GPU_SW_Frame: PAVFrame;
    GPU_Device_Ref: PAVBufferRef;
    SWS_Src_Fmt: TAVPixelFormat;
    procedure Init;
    procedure Free;
    function IsVideo: Boolean;
    function IsAudio: Boolean;
  end;

  PCodec_Stream_ = ^TCodec_Stream_;
  TCodec_Stream_Pool_Decl = TGenericsList<PCodec_Stream_>;

  TCodec_Stream_Pool = class(TCodec_Stream_Pool_Decl)
  public
    { The single switch. True: try the hardware decoders of this platform and
      use the software decoder when none really opens. }
    GPU: Boolean;
    constructor Create;
    destructor Destroy; override;
    procedure Clean;
    function Try_Open_GPU(p: PCodec_Stream_; par: PAVCodecParameters): Boolean;
    procedure BuildCodec(FFormatCtx: PAVFormatContext);
  end;

  TFFMPEG_Player_Video_Transform = class(TCore_Object_Intermediate)
  public
    Trigger: TFFMPEG_Player_Extract_Tool;
    Width, Height: integer;
    Ready: Boolean;
    constructor Create(Trigger_: TFFMPEG_Player_Extract_Tool; Width_, Height_: TGeoFloat);
    destructor Destroy; override;
    procedure Transform(Input: PCodec_Stream_; Output_: TRaster; CopyFrame_: Boolean);
  end;

  TFFMPEG_Audio_Transform = class;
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

  TFFMPEG_Audio_Transform = class(TCore_Object_Intermediate)
  private
    FBuff: TMem64;
    FBassData: TBASS_Proc_Data;
    FBASS_STREAM: HSTREAM;
    function Output_Capacity_Samples: integer;
    function Convert_To_Buffer(Input: PCodec_Stream_): integer;
  public
    Trigger: TFFMPEG_Player_Extract_Tool;
    Ready: Boolean;
    constructor Create(Trigger_: TFFMPEG_Player_Extract_Tool);
    destructor Destroy; override;
    property Buff: TMem64 read FBuff;
    procedure TransformTo(Input: PCodec_Stream_; Output_: TMem64);
    function FlushFrame(Input: PCodec_Stream_): integer; overload;
    procedure Flush(p: PByte; siz: integer); overload;
    procedure Flush(Mem_: TMem64); overload;
    procedure Clear;
    function Prepare: Boolean;
    function Play(restart_: Boolean): Boolean;
    procedure Stop;
    function isStop: Boolean;
    function isPrepare: Boolean;
    function isPlaying: Boolean;
    function isWaiting: Boolean;
    function Played_Seconds: Double;
  end;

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

  TFFMPEG_Player_Sync_Tool = class(TCore_Object_Intermediate)
  protected
    FAudioDelay: Double;
    FSyncAccuracy: Double;
    FVideoTrans: TFFMPEG_Player_Video_Transform;
    FAudioTrans: TFFMPEG_Audio_Transform;
    FRealTimeMode: Boolean;
    FCalibration: Boolean;
    FCalibration_Video_PTS, FCalibration_Audio_PTS: Double;
    FCalibration_Time: TTimeTick;
    FVideo_Codec_Stream, FAudio_Codec_Stream: PCodec_Stream_;
    FSerialized_Tool: TRasterSerialized;
    FAuto_Write_Serialized: Boolean;
    procedure SetRealTimeMode(const Value: Boolean);
    procedure Set_Serialized_Tool(const Value: TRasterSerialized);
    procedure Set_Auto_Write_Serialized(const Value: Boolean);
  private
    FStartWall: TTimeTick;
    FAudioBasePTS: Double;
    FAudioClock: Boolean;
    FAlignReady: Boolean;   // the queue was placed on the sound card at the start PTS
    FLastMaster: Double;
    FAudioLastPos: Double;
    FAudioStallTick: TTimeTick;
    FAudioRetryTick: TTimeTick;
    FAudioFailLogged: Boolean;
    FAudioFedPTS: Double;
    FDropped_Video: Int64;
    FDropped_Audio: Int64;
    procedure StartPlayback();
    function Master_Time(): Double;
    procedure Reset_Clock();
  public
    Player: TFFMPEG_Player_Extract_Tool;
    Raster_Frag_Order: TRaster_Frag_Order;
    Audio_Frag_Order: TAudio_Frag_Order;
    Last_Process_Is_Video, Last_Process_Is_Audio: Boolean;
    Process_Video_Num, Process_Audio_Num: Int64;
    constructor Create(Player_: TFFMPEG_Player_Extract_Tool; Width_, Height_: TGeoFloat);
    destructor Destroy; override;
    procedure Process(Input: PCodec_Stream_); overload;
    procedure Set_Codec_Stream(Codec_Stream_: PCodec_Stream_);
    procedure Sync(); overload;
    procedure Sync(AudioDelay_, Accuracy_: Double); overload;
    function Update(raster: TRaster): Boolean;
    property RealTimeMode: Boolean read FRealTimeMode write SetRealTimeMode;
    property VideoTrans: TFFMPEG_Player_Video_Transform read FVideoTrans;
    property AudioTrans: TFFMPEG_Audio_Transform read FAudioTrans;
    // rasterization Serialized_Tool.
    property Serialized: TRasterSerialized read FSerialized_Tool write Set_Serialized_Tool;
    property Serialized_Tool: TRasterSerialized read FSerialized_Tool write Set_Serialized_Tool;
    property Auto_Write_Serialized: Boolean read FAuto_Write_Serialized write Set_Auto_Write_Serialized;
    { Diagnostics. }
    property Dropped_Video_Frames: Int64 read FDropped_Video;
    property Dropped_Audio_Fragments: Int64 read FDropped_Audio;
    { How far the decoded sound is ahead of the last master value, in seconds.
      A caller that chooses when to decode (instead of decoding as fast as it
      can) should keep decoding while this is below about 0.5 s: the sound card
      is the master clock, and a starved card plays silence that cannot be
      recovered later - the whole file then runs slower than real time. }
    function Audio_Lead_Seconds: Double;
    { The master clock value used for pacing, in seconds of media time. }
    function Master_Seconds: Double;
    { Starts the sound card at the master time given; Update calls it until it
      succeeds. Public so a caller can force the attempt after a device change. }
    function Try_Start_Audio(Now_: Double): Boolean;
  end;

  TDecode_State = (dsVideo, dsAudio, dsIgnore, dsError);
  TOn_Frame = procedure(Sender: TFFMPEG_Player_Extract_Tool; Codec_Stream_: PCodec_Stream_) of object;
  TVideoStream_Size_Pool = TBigList<TRectV2>;

  TFFMPEG_Player_Extract_Tool = class(TCore_Object_Intermediate)
  private
    FURL: TPascalString;
    FFormatCtx: PAVFormatContext;
    FPacket: PAVPacket;
    FCodec_Stream_Pool: TCodec_Stream_Pool;
    FDraining: Boolean;
    { Only the two streams the caller selected are decoded and fed. Without
      this guard every audio track of a multi-track file published frames and
      Current_Audio jumped between tracks. }
    function Is_Selected_Stream(Codec_Stream_: PCodec_Stream_): Boolean;
    function Publish(Codec_Stream_: PCodec_Stream_; Fire_Event: Boolean): TDecode_State;
    function Receive_Stream(Codec_Stream_: PCodec_Stream_; Fire_Event: Boolean): TDecode_State;
    function ReadFrameInternal(Fire_Event: Boolean): TDecode_State;
  public
    FGPU_Requested: Boolean;
    FGPU_Active: Boolean;
    FGPU_Backend: string;
    Current_Video, Current_Audio: PCodec_Stream_;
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
    property URL: TPascalString read FURL;
    { Read only view of the decoded streams, for callers that inspect them. }
    property Streams: TCodec_Stream_Pool read FCodec_Stream_Pool;
    { The single GPU switch, same meaning as in the reader and the writer: try
      the hardware decoders this machine can run, use software when none
      opens. Set before OpenURL (or use the library-wide default). }
    property GPU: Boolean read FGPU_Requested write FGPU_Requested;
    property GPU_Active: Boolean read FGPU_Active;
    property GPU_Backend: string read FGPU_Backend;

    constructor Create(URL_: TPascalString); overload;
    constructor Create(URL_: TPascalString; RTSP_Used_TCP_: Boolean); overload;
    destructor Destroy; override;
    function OpenURL(URL_: TPascalString; RTSP_Used_TCP_: Boolean): Boolean;
    function ReadAndDecodeFrame(): TDecode_State;
    procedure Close;
    function Get_VideoStream_Fit(Width_, Height_: TGeoFloat): TVideoStream_Size_Pool;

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
  end;

function DO_BASS_STREAMPROC(Handle: HSTREAM; Buff: Pointer; siz_: DWord; User_: Pointer): DWord; {$IFDEF MSWINDOWS}stdcall{$ELSE}cdecl{$ENDIF};

implementation

const
  C_Out_Rate = 44100;
  C_Out_Channels = 2;
  C_Out_Sample_Size = 4; // AV_SAMPLE_FMT_FLT
  C_Bytes_Per_Second = C_Out_Rate * C_Out_Channels * C_Out_Sample_Size;
  C_Late_Drop = 0.20;
  { How far the decoded sound may run ahead of the master before the excess is
    thrown away. This is a memory guard only, not a sync guard: data ahead of
    the master is *future* sound and is the normal state when the caller decodes
    a couple of seconds ahead of playback. It used to be 2 s, which is inside
    the lead a 50-frame video queue creates at 24 fps (~2.1 s) - every audio
    packet of such a file was dropped, the card went silent for good at the
    first underrun and the whole file played without sound. }
  C_Max_Audio_Lead = 10.0;
  C_Start_Tolerance = 0.04;
  { How often a failed sound card start is retried, and how many decoded audio
    fragments are kept while the sound card is not running. The second bound
    only matters when the audio device can never be opened: without it the
    fragment queue grew for the whole file. }
  C_Audio_Retry_Ms = 100;
  C_Max_Queued_Audio = 1024;
  { A stalled card that already received sound and still does not consume any
    of it after this long is re-armed at the current master. }
  C_Audio_Restart_Ms = 750;

function DO_BASS_STREAMPROC(Handle: HSTREAM; Buff: Pointer; siz_: DWord; User_: Pointer): DWord; {$IFDEF MSWINDOWS}stdcall{$ELSE}cdecl{$ENDIF};
var
  BASS_Data_: PBASS_Proc_Data;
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

function CodecName(const codec: PAVCodec): string;
begin
  if (codec <> nil) and (codec^.name <> nil) then
      Result := string(AnsiString(codec^.name))
  else
      Result := '<nil>';
end;

{ Nominal frame rate of a stream, in frames per second.

  Identical rule to Z.FFMPEG.Reader: a demuxer may report r_frame_rate as a
  "max" value on VFR material, and a raw H.264 elementary stream is parsed
  as two fields per frame so its r_frame_rate is twice the frame rate
  (50 for a 25 fps file). With no container timestamps there is nothing to
  contradict that, and pacing driven by it runs at double speed. The average
  rate measured over the whole stream is the truth in that case. }
function Stream_Frame_Rate(const st: PAVStream): Double;
var
  r: Double;
begin
  Result := 0;
  if st = nil then
      exit;
  if (st^.r_frame_rate.num > 0) and (st^.r_frame_rate.den > 0) then
      r := st^.r_frame_rate.num / st^.r_frame_rate.den
  else
      r := 0;
  if (r <= 0) or (r > 1000) then
    begin
      if (st^.avg_frame_rate.num > 0) and (st^.avg_frame_rate.den > 0) then
          r := st^.avg_frame_rate.num / st^.avg_frame_rate.den;
    end
  else if (st^.duration = AV_NOPTS_VALUE) and (st^.nb_frames <= 0) and
    (st^.avg_frame_rate.num > 0) and (st^.avg_frame_rate.den > 0) then
    begin
      if (st^.avg_frame_rate.num / st^.avg_frame_rate.den) * 1.5 < r then
          r := st^.avg_frame_rate.num / st^.avg_frame_rate.den;
    end;
  Result := umlMax(r, 0);
end;

{ Frame time in seconds relative to the stream start, -1 when unknown. }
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
  if st^.start_time <> AV_NOPTS_VALUE then
    begin
      base := st^.start_time * av_q2d(st^.time_base);
      Result := Result - base;
    end;
end;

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

  The raster buffer is a plain W*H*4 block, but the FFmpeg frame may have a
  line stride rounded up for alignment (540 px wide -> 2160 bytes requested,
  2176 delivered). The old code addressed the destination as
  "@Raster.Bits^[y * W * 4]" while Bits is a PRColorArray, i.e. an array of
  4-byte TRColor items, so the index was multiplied by four again: every row
  landed at y*W*16 instead of y*W*4 and the lower rows were written far past
  the end of the buffer. That is a heap overrun, not a rendering glitch - it
  faulted as soon as the stride was padded, which is why 320x240 and native
  1080x1920 survived while 1080x1920 scaled into 540x960 crashed instantly.
  Address the block as bytes here; never let the element size of Bits take
  part in a byte offset. }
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

  { A zero stride carries no usable line information. A negative one addresses
    the frame bottom up; the row loop keeps working because it steps by the
    signed stride, so do not special case it into the fast path. }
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

{ Creates the float-stereo 44100 converter of one audio stream. }
function CreateSWR(const CodecContext: PAVCodecContext): PSwrContext;
var
  out_layout, in_layout: TAVChannelLayout;
  r: integer;
begin
  Result := nil;
  if CodecContext = nil then
      exit;
  FillChar(out_layout, SizeOf(out_layout), 0);
  FillChar(in_layout, SizeOf(in_layout), 0);
  av_channel_layout_default(@out_layout, C_Out_Channels);
  if CodecContext^.ch_layout.nb_channels > 0 then
      av_channel_layout_copy(@in_layout, @CodecContext^.ch_layout)
  else
      av_channel_layout_default(@in_layout, 2);

  Result := swr_alloc();
  if Result <> nil then
    begin
      r := swr_alloc_set_opts2(@Result,
        @out_layout, AV_SAMPLE_FMT_FLT, C_Out_Rate,
        @in_layout, CodecContext^.sample_fmt, CodecContext^.sample_rate,
        0, nil);
      if r < 0 then
        begin
          DoStatus('swr_alloc_set_opts2 failed: %s', [av_err2str(r)]);
          swr_free(@Result);
        end
      else
        begin
          r := swr_init(Result);
          if r < 0 then
            begin
              DoStatus('swr_init failed: %s', [av_err2str(r)]);
              swr_free(@Result);
            end;
        end;
    end;
  av_channel_layout_uninit(@in_layout);
  av_channel_layout_uninit(@out_layout);
end;

{----------------------------- TCodec_Stream_ -------------------------------}

procedure TCodec_Stream_.Init;
begin
  CodecContext := nil;
  Codec := nil;
  StreamIndex := -1;
  Stream := nil;
  FrameRGB := nil;
  FrameRGB_buffer := nil;
  SWS_CTX := nil;
  SWR_CTX := nil;
  Frame := nil;
  TB := 0;
  Out_Width := 0;
  Out_Height := 0;
  Last_Time := 0;
  Frame_Num := 0;
  Sent_EOF := False;
  Drained := False;
  GPU_Active := False;
  GPU_Pix_Fmt := AV_PIX_FMT_NONE;
  GPU_Device_Type := GPU_No_Device;
  GPU_Backend := 'software';
  GPU_SW_Frame := nil;
  GPU_Device_Ref := nil;
  SWS_Src_Fmt := AV_PIX_FMT_NONE;
end;

procedure TCodec_Stream_.Free;
begin
  if CodecContext <> nil then
      avcodec_free_context(@CodecContext);
  if SWR_CTX <> nil then
      swr_free(@SWR_CTX);
  if SWS_CTX <> nil then
      sws_freeContext(SWS_CTX);
  if FrameRGB_buffer <> nil then
      av_freep(@FrameRGB_buffer);
  if FrameRGB <> nil then
      av_frame_free(@FrameRGB);
  if Frame <> nil then
      av_frame_free(@Frame);
  if GPU_SW_Frame <> nil then
      av_frame_free(@GPU_SW_Frame);
  if GPU_Device_Ref <> nil then
      av_buffer_unref(@GPU_Device_Ref);

  CodecContext := nil;
  Codec := nil;
  StreamIndex := -1;
  Stream := nil;
  FrameRGB := nil;
  FrameRGB_buffer := nil;
  SWS_CTX := nil;
  SWR_CTX := nil;
  Frame := nil;
  Out_Width := 0;
  Out_Height := 0;
  Last_Time := 0;
  Frame_Num := 0;
  Sent_EOF := False;
  Drained := False;
end;

function TCodec_Stream_.IsVideo: Boolean;
begin
  Result := (CodecContext <> nil) and (CodecContext^.codec_type = AVMEDIA_TYPE_VIDEO);
end;

function TCodec_Stream_.IsAudio: Boolean;
begin
  Result := (CodecContext <> nil) and (CodecContext^.codec_type = AVMEDIA_TYPE_AUDIO);
end;

constructor TCodec_Stream_Pool.Create;
begin
  inherited Create;
end;

destructor TCodec_Stream_Pool.Destroy;
begin
  Clean;
  inherited Destroy;
end;

procedure TCodec_Stream_Pool.Clean;var
  i: integer;
begin
  for i := 0 to Count - 1 do
    if Items[i] <> nil then
      begin
        Items[i]^.Free;
        Dispose(Items[i]);
      end;
  inherited Clear;
end;

{ One video stream on hardware. False leaves the record untouched, so the
  caller builds the software decoder exactly as it always did. }
function TCodec_Stream_Pool.Try_Open_GPU(p: PCodec_Stream_;
  par: PAVCodecParameters): Boolean;
var
  h: TFFMPEG_GPU_Decoder_Handle;
begin
  Result := FFMPEG_GPU_Open_Decoder_Any(p^.Codec, par, h);
  if not Result then
      exit;
  p^.Codec := h.Codec;
  p^.CodecContext := h.Context;
  p^.GPU_Device_Ref := h.Device_Ref;
  p^.GPU_Device_Type := h.Device_Type;
  p^.GPU_Pix_Fmt := h.Pix_Fmt;
  p^.GPU_Backend := h.Backend;
  p^.GPU_Active := True;
  DoStatus('player: stream %d decoding through %s', [p^.StreamIndex, h.Backend]);
end;

procedure TCodec_Stream_Pool.BuildCodec(FFormatCtx: PAVFormatContext);
var
  i: integer;
  av_st: PAVStream;
  par: PAVCodecParameters;
  p: PCodec_Stream_;
  r: integer;
begin
  if FFormatCtx = nil then
      exit;
  for i := 0 to FFormatCtx^.nb_streams - 1 do
    begin
      av_st := av_stream_get(FFormatCtx, i);
      if av_st = nil then
          continue;
      par := av_st^.codecpar;
      if par = nil then
          continue;
      if not(par^.codec_type in [AVMEDIA_TYPE_VIDEO, AVMEDIA_TYPE_AUDIO]) then
          continue;

      new(p);
      p^.Init;
      p^.StreamIndex := i;
      p^.Stream := av_st;
      p^.Codec := avcodec_find_decoder(par^.codec_id);
      if p^.Codec = nil then
        begin
          DoStatus('codec not found for stream %d (id %d)', [i, integer(par^.codec_id)]);
          Dispose(p);
          continue;
        end;

      { Hardware first when the switch is on; only video has anything to put
        on a video device, and a failed attempt leaves the record clean. }
      if GPU and (par^.codec_type = AVMEDIA_TYPE_VIDEO) and Try_Open_GPU(p, par) then
        begin
          { Nothing else to do: the context is open and owns its decoder. }
        end
      else
        begin
          p^.CodecContext := avcodec_alloc_context3(p^.Codec);
          if p^.CodecContext = nil then
            begin
              DoStatus('avcodec_alloc_context3 failed for stream %d', [i]);
              Dispose(p);
              continue;
            end;

          r := avcodec_parameters_to_context(p^.CodecContext, par);
          if r < 0 then
            begin
              DoStatus('parameters_to_context failed for stream %d: %s', [i, av_err2str(r)]);
              p^.Free;
              Dispose(p);
              continue;
            end;

          r := avcodec_open2(p^.CodecContext, p^.Codec, nil);
          if r < 0 then
            begin
              DoStatus('could not open %s for stream %d: %s', [CodecName(p^.Codec), i, av_err2str(r)]);
              p^.Free;
              Dispose(p);
              continue;
            end;
        end;

      p^.Frame := av_frame_alloc();
      if p^.Frame = nil then
        begin
          DoStatus('av_frame_alloc failed for stream %d', [i]);
          p^.Free;
          Dispose(p);
          continue;
        end;

      if (av_st^.time_base.num > 0) and (av_st^.time_base.den > 0) then
          p^.TB := av_st^.time_base.num / av_st^.time_base.den
      else
          p^.TB := 0;

      Add(p);
    end;
end;

{------------------------- TFFMPEG_Player_Video_Transform -------------------}

constructor TFFMPEG_Player_Video_Transform.Create(Trigger_: TFFMPEG_Player_Extract_Tool; Width_, Height_: TGeoFloat);
var
  i: integer;
  p: PCodec_Stream_;
  R: TRectV2;
  W_, H_: integer;
  src_w, src_h: integer;
begin
  inherited Create;
  Trigger := Trigger_;
  Ready := False;

  if not Trigger.Enabled_Video then
      exit;
  for i := 0 to Trigger.FCodec_Stream_Pool.Count - 1 do
    begin
      p := Trigger.FCodec_Stream_Pool[i];
      if not p^.IsVideo then
          continue;
      src_w := p^.CodecContext^.width;
      src_h := p^.CodecContext^.height;
      if (src_w <= 0) or (src_h <= 0) then
          continue;

      if (p^.FrameRGB <> nil) and (p^.SWS_CTX <> nil) then
        begin
          Ready := True;
          continue;
        end;

      if Width_ <= 0 then
          W_ := src_w
      else
          W_ := Round(Width_);
      if Height_ <= 0 then
          H_ := src_h
      else
          H_ := Round(Height_);

      R := FitRect(src_w, src_h, RectV2(0, 0, W_, H_));
      p^.Out_Width := Round(RectWidth(R));
      p^.Out_Height := Round(RectHeight(R));
      if (p^.Out_Width <= 0) or (p^.Out_Height <= 0) then
          continue;

      if not AllocBGRAFrame(p^.Out_Width, p^.Out_Height, p^.FrameRGB, p^.FrameRGB_buffer) then
        begin
          DoStatus('could not allocate the BGRA frame for stream %d', [p^.StreamIndex]);
          continue;
        end;

      p^.SWS_CTX := sws_getContext(src_w, src_h, p^.CodecContext^.pix_fmt,
        p^.Out_Width, p^.Out_Height, AV_PIX_FMT_BGRA,
        Integer(SWS_BILINEAR), nil, nil, nil);
      p^.SWS_Src_Fmt := p^.CodecContext^.pix_fmt;
      if p^.SWS_CTX = nil then
        begin
          DoStatus('sws_getContext failed for stream %d', [p^.StreamIndex]);
          av_freep(@p^.FrameRGB_buffer);
          av_frame_free(@p^.FrameRGB);
          continue;
        end;

      if not Ready then
        begin
          Width := p^.Out_Width;
          Height := p^.Out_Height;
        end;
      Ready := True;
    end;
end;

destructor TFFMPEG_Player_Video_Transform.Destroy;
begin
  inherited Destroy;
end;

procedure TFFMPEG_Player_Video_Transform.Transform(Input: PCodec_Stream_; Output_: TRaster; CopyFrame_: Boolean);
var
  src: PAVFrame;
  fmt: TAVPixelFormat;
begin
  if (not Ready) or (Input = nil) or (Input^.Frame = nil) then
      exit;
  if (Input^.FrameRGB = nil) then
      exit;

  { Device frames cannot be scaled directly: take the system memory mirror. }
  src := Input^.Frame;
  if Input^.GPU_Active then
    begin
      src := FFMPEG_GPU_Source_Frame(Input^.Frame, Input^.GPU_SW_Frame, Input^.GPU_Pix_Fmt);
      if (src = nil) and (Input^.GPU_Pix_Fmt <> AV_PIX_FMT_NONE) then
        begin
          Input^.GPU_Active := False;
          Input^.GPU_Pix_Fmt := AV_PIX_FMT_NONE;
          Input^.GPU_Backend := 'software';
          DoStatus('player: stream %d lost its hardware frames, continuing in software',
            [Input^.StreamIndex]);
          src := Input^.Frame;
        end;
    end;
  if src = nil then
      exit;

  if (src^.width <> Input^.CodecContext^.width) or
    (src^.height <> Input^.CodecContext^.height) then
    begin
      DoStatus('video transform: frame %dx%d differs from the scaler %dx%d',
        [src^.width, src^.height,
        Input^.CodecContext^.width, Input^.CodecContext^.height]);
      exit;
    end;

  { The first frame decides the real format, and a hardware decoder that did
    not engage delivers the software one on the same context. }
  fmt := TAVPixelFormat(src^.format);
  if (Input^.SWS_CTX = nil) or (fmt <> Input^.SWS_Src_Fmt) then
    begin
      if Input^.SWS_CTX <> nil then
          sws_freeContext(Input^.SWS_CTX);
      Input^.SWS_CTX := sws_getContext(src^.width, src^.height, fmt,
        Input^.Out_Width, Input^.Out_Height, AV_PIX_FMT_BGRA,
        Integer(SWS_BILINEAR), nil, nil, nil);
      Input^.SWS_Src_Fmt := fmt;
      if Input^.SWS_CTX = nil then
        begin
          DoStatus('video transform: sws_getContext failed for format %d', [integer(fmt)]);
          exit;
        end;
    end;

  if sws_scale(Input^.SWS_CTX, av_frame_data_ptr(src), av_frame_line_ptr(src), 0, src^.height,
    av_frame_data_ptr(Input^.FrameRGB), av_frame_line_ptr(Input^.FrameRGB)) <> Input^.Out_Height then
    begin
      DoStatus('video transform: sws_scale produced a short frame');
      exit;
    end;

  if CopyFrame_ then
      CopyBGRAFrame(Input^.FrameRGB, Output_, Input^.Out_Width, Input^.Out_Height)
  else
      Output_.SetWorkMemory(Input^.FrameRGB^.data[0], Input^.Out_Width, Input^.Out_Height);
end;

{--------------------------- TFFMPEG_Audio_Transform ------------------------}

procedure TBASS_Frag_Order.DoFree(var Data: TMem64);
begin
  DisposeObjectAndNil(Data);
end;

constructor TFFMPEG_Audio_Transform.Create(Trigger_: TFFMPEG_Player_Extract_Tool);
var
  i: integer;
  p: PCodec_Stream_;
begin
  inherited Create;
  Trigger := Trigger_;
  Ready := False;
  FBASS_STREAM := 0;

  if Trigger.Enabled_Audio then
    for i := 0 to Trigger.FCodec_Stream_Pool.Count - 1 do
      begin
        p := Trigger.FCodec_Stream_Pool[i];
        if not p^.IsAudio then
            continue;
        if p^.SWR_CTX = nil then
            p^.SWR_CTX := CreateSWR(p^.CodecContext);
        if p^.SWR_CTX <> nil then
            Ready := True;
      end;

  FBuff := TMem64.Create;
  FBuff.Size := C_Bytes_Per_Second;
  FBassData.Owner := self;
  FBassData.BASS_FRAG_Order := TBASS_Frag_Order.Create;
  FBassData.Critical := TCritical.Create(ClassName + '.Critical');

  if Trigger.Enabled_Audio and Bass_Available then
    begin
      if not BASS_Init(-1, C_Out_Rate, 0, {$IFDEF MSWINDOWS}0{$ELSE}nil{$ENDIF}, nil) then
        begin
          if BASS_ErrorGetCode() <> BASS_ERROR_ALREADY then
              DoStatus('BASS init failed (%d)', [BASS_ErrorGetCode]);
        end;
    end;
end;

destructor TFFMPEG_Audio_Transform.Destroy;
begin
  if Bass_Available and (FBASS_STREAM > 0) then
    begin
      BASS_ChannelStop(FBASS_STREAM);
      BASS_StreamFree(FBASS_STREAM);
      FBASS_STREAM := 0;
    end;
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

{ out_count is in samples; the old code passed a byte count. }
function TFFMPEG_Audio_Transform.Convert_To_Buffer(Input: PCodec_Stream_): integer;
var
  cap, got, need: integer;
  p: PByte;
begin
  Result := 0;
  if (not Ready) or (Input = nil) or (Input^.Frame = nil) then
      exit;
  if Input^.SWR_CTX = nil then
      Input^.SWR_CTX := CreateSWR(Input^.CodecContext);
  if Input^.SWR_CTX = nil then
      exit;
  if Input^.Frame^.nb_samples <= 0 then
      exit;

  need := swr_get_out_samples(Input^.SWR_CTX, Input^.Frame^.nb_samples);
  if need <= 0 then
      need := Input^.Frame^.nb_samples;
  cap := Output_Capacity_Samples;
  if need > cap then
    begin
      FBuff.Size := need * C_Out_Channels * C_Out_Sample_Size;
      cap := Output_Capacity_Samples;
    end;

  p := FBuff.Memory;
  got := swr_convert(Input^.SWR_CTX, @p, cap, av_frame_data_ptr(Input^.Frame), Input^.Frame^.nb_samples);
  if got < 0 then
    begin
      DoStatus('swr_convert failed: %s', [av_err2str(got)]);
      exit;
    end;
  Result := got * C_Out_Channels * C_Out_Sample_Size;
end;

procedure TFFMPEG_Audio_Transform.TransformTo(Input: PCodec_Stream_; Output_: TMem64);
var
  siz: integer;
begin
  siz := Convert_To_Buffer(Input);
  if siz <= 0 then
    begin
      Output_.Size := 0;
      exit;
    end;
  Output_.Size := siz;
  CopyPtr(FBuff.Memory, Output_.Memory, siz);
end;

function TFFMPEG_Audio_Transform.FlushFrame(Input: PCodec_Stream_): integer;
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
  if (not Ready) or (not Bass_Available) then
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

function TFFMPEG_Audio_Transform.isStop: Boolean;
begin
  Result := True;
  if (not Ready) or (not Bass_Available) or (FBASS_STREAM <= 0) then
      exit;
  Result := BASS_ChannelIsActive(FBASS_STREAM) = BASS_ACTIVE_STOPPED;
end;

function TFFMPEG_Audio_Transform.isPrepare: Boolean;
begin
  Result := Ready and Bass_Available and (FBASS_STREAM > 0);
end;

function TFFMPEG_Audio_Transform.isPlaying: Boolean;
begin
  Result := Ready and Bass_Available and (FBASS_STREAM > 0) and
    (BASS_ChannelIsActive(FBASS_STREAM) in [BASS_ACTIVE_PLAYING, BASS_ACTIVE_STALLED]);
end;

function TFFMPEG_Audio_Transform.isWaiting: Boolean;
begin
  Result := Ready and Bass_Available and (FBASS_STREAM > 0) and
    (BASS_ChannelIsActive(FBASS_STREAM) = BASS_ACTIVE_STALLED);
end;

function TFFMPEG_Audio_Transform.Played_Seconds: Double;
begin
  Result := 0;
  if (not Ready) or (not Bass_Available) or (FBASS_STREAM <= 0) then
      exit;
  Result := BASS_ChannelGetPosition(FBASS_STREAM, BASS_POS_BYTE) / C_Bytes_Per_Second;
end;

{--------------------------- TFFMPEG_Player_Sync_Tool -----------------------}

procedure TRaster_Frag_Order.DoFree(var Data: TRaster_Frag);
begin
  DisposeObjectAndNil(Data.VideoData);
end;

procedure TAudio_Frag_Order.DoFree(var Data: TAudio_Frag);
begin
  DisposeObjectAndNil(Data.AudioData);
end;

procedure TFFMPEG_Player_Sync_Tool.SetRealTimeMode(const Value: Boolean);
begin
  FRealTimeMode := Value;
  FAudioTrans.Stop;
  if FRealTimeMode then
    begin
      Raster_Frag_Order.Clear;
      Audio_Frag_Order.Clear;
    end;
  Reset_Clock();
end;

procedure TFFMPEG_Player_Sync_Tool.Set_Serialized_Tool(const Value: TRasterSerialized);
begin
  FSerialized_Tool := Value;
end;

procedure TFFMPEG_Player_Sync_Tool.Set_Auto_Write_Serialized(const Value: Boolean);
begin
  FAuto_Write_Serialized := Value;
end;

procedure TFFMPEG_Player_Sync_Tool.Reset_Clock;
begin
  FCalibration := False;
  FCalibration_Video_PTS := 0;
  FCalibration_Audio_PTS := 0;
  FCalibration_Time := 0;
  FStartWall := 0;
  FAudioBasePTS := 0;
  FAudioClock := False;
  FAlignReady := False;
  FAudioLastPos := 0;
  FAudioStallTick := 0;
  FAudioRetryTick := 0;
  FAudioFailLogged := False;
  FAudioFedPTS := 0;
  FLastMaster := 0;
end;

constructor TFFMPEG_Player_Sync_Tool.Create(Player_: TFFMPEG_Player_Extract_Tool; Width_, Height_: TGeoFloat);
begin
  inherited Create;
  Player := Player_;
  FVideo_Codec_Stream := Player.Current_Video;
  FAudio_Codec_Stream := Player.Current_Audio;
  FAudioDelay := 0;
  FSyncAccuracy := 0.1;
  Raster_Frag_Order := TRaster_Frag_Order.Create;
  Audio_Frag_Order := TAudio_Frag_Order.Create;
  FVideoTrans := TFFMPEG_Player_Video_Transform.Create(Player, Width_, Height_);
  FAudioTrans := TFFMPEG_Audio_Transform.Create(Player);
  if FAudioTrans.Ready then
      FAudioTrans.Prepare;
  FRealTimeMode := False;
  FSerialized_Tool := nil;
  FAuto_Write_Serialized := False;
  Last_Process_Is_Video := False;
  Last_Process_Is_Audio := False;
  Process_Video_Num := 0;
  Process_Audio_Num := 0;
  FDropped_Video := 0;
  FDropped_Audio := 0;
  Reset_Clock();
end;

destructor TFFMPEG_Player_Sync_Tool.Destroy;
begin
  DisposeObjectAndNil(FAudioTrans);
  DisposeObjectAndNil(FVideoTrans);
  DisposeObjectAndNil(Audio_Frag_Order);
  DisposeObjectAndNil(Raster_Frag_Order);
  inherited Destroy;
end;

procedure TFFMPEG_Player_Sync_Tool.Process(Input: PCodec_Stream_);
var
  VF: TRaster_Frag;
  AF: TAudio_Frag;
  t: Double;
  copy_: TMRaster;
begin
  Last_Process_Is_Video := False;
  Last_Process_Is_Audio := False;

  if FVideoTrans.Ready and Input^.IsVideo and (Input = FVideo_Codec_Stream) then
    begin
      t := Input^.Last_Time;
      VF.PTS := t;
      VF.VideoData := NewRaster();
      FVideoTrans.Transform(Input, VF.VideoData, True);
      { Serialization must not consume the raster that is about to be shown;
        the old code recycled its memory and queued an empty frame. }
      if FAuto_Write_Serialized and (FSerialized_Tool <> nil) and (VF.VideoData.Bits <> nil) then
        begin
          copy_ := NewRaster();
          copy_.SetSize(VF.VideoData.Width, VF.VideoData.Height);
          CopyRColor(VF.VideoData.Bits^[0], copy_.Bits^[0], VF.VideoData.Width * VF.VideoData.Height);
          copy_.SerializedAndRecycleMemory(FSerialized_Tool);
          DisposeObject(copy_);
        end;
      Raster_Frag_Order.Push(VF);
      Last_Process_Is_Video := True;
      inc(Process_Video_Num);
    end
  else if (not FRealTimeMode) and FAudioTrans.Ready and Input^.IsAudio and (Input = FAudio_Codec_Stream) then
    begin
      t := Input^.Last_Time;
      if FAudioTrans.isPlaying then
        begin
          if (FCalibration) and (t > FLastMaster + C_Max_Audio_Lead) then
            begin
              inc(FDropped_Audio);
              exit;
            end;
          FAudioTrans.FlushFrame(Input);
          FAudioFedPTS := t;
        end
      else
        begin
          AF.PTS := t;
          AF.AudioData := TMem64.Create;
          FAudioTrans.TransformTo(Input, AF.AudioData);
          { Bounded window while the card is not running: an audio device that
            never opens would otherwise collect the whole file's sound. }
          while Audio_Frag_Order.Num >= C_Max_Queued_Audio do
            begin
              Audio_Frag_Order.Next;
              inc(FDropped_Audio);
            end;
          Audio_Frag_Order.Push(AF);
          FAudioFedPTS := t;
        end;
      Last_Process_Is_Audio := True;
      inc(Process_Audio_Num);
    end;
end;

procedure TFFMPEG_Player_Sync_Tool.Set_Codec_Stream(Codec_Stream_: PCodec_Stream_);
begin
  if Codec_Stream_ = nil then
      exit;
  if FVideoTrans.Ready and Codec_Stream_^.IsVideo then
    begin
      if FVideo_Codec_Stream <> Codec_Stream_ then
        begin
          FVideo_Codec_Stream := Codec_Stream_;
          Raster_Frag_Order.Clear;
          Reset_Clock();
        end;
    end
  else if FAudioTrans.Ready and Codec_Stream_^.IsAudio then
    begin
      if FAudio_Codec_Stream <> Codec_Stream_ then
        begin
          FAudio_Codec_Stream := Codec_Stream_;
          { Only the audio side is reset; the old code also dropped the video
            queue of the other stream. }
          FAudioTrans.Stop;
          Audio_Frag_Order.Clear;
          Reset_Clock();
        end;
    end;
end;

procedure TFFMPEG_Player_Sync_Tool.Sync();
begin
  FAudioTrans.Stop;
  FAudioTrans.Clear;
  Audio_Frag_Order.Clear;
  Reset_Clock();
end;

procedure TFFMPEG_Player_Sync_Tool.Sync(AudioDelay_, Accuracy_: Double);
begin
  FAudioDelay := AudioDelay_;
  FSyncAccuracy := Accuracy_;
  Sync();
end;

{ Commits the playback anchor at the first video frame that is going to be
  shown.

  The sound card is *not* started here any more. The first Update normally
  arrives before a single audio fragment has been decoded (the demuxer hands
  out the leading video packets first), and the old code committed the anchor
  anyway, left FAlignReady false and never tried again: the picture played and
  the file stayed silent for its whole length - the reported "first play has
  no sound". The anchor is committed at the picture, and Try_Start_Audio()
  puts the sound on the card as soon as there is something to play, which may
  be the next Update or a hundred milliseconds later. }
procedure TFFMPEG_Player_Sync_Tool.StartPlayback;
begin
  if Raster_Frag_Order.Num <= 0 then
      exit;
  FCalibration := True;
  FCalibration_Video_PTS := Raster_Frag_Order.Current^.Data.PTS;
  FCalibration_Time := GetTimeTick;
  FStartWall := FCalibration_Time;
  FAudioClock := False;
  FAlignReady := False;
  FCalibration_Audio_PTS := 0;
  FAudioBasePTS := 0;
  FAudioLastPos := 0;
  FAudioStallTick := 0;
  FAudioRetryTick := 0;
end;

{ Starts the sound card, aligned to the master clock position Now_.

  Fragments that are already behind the master are dropped, the first kept one
  becomes the audio base, so the audio clock carries the same value as the wall
  clock at the moment of the switch. Nothing is started when the queue is
  empty yet, and a failed start is retried at most every C_Audio_Retry_Ms so a
  machine with no usable output device does not call BASS sixty times a second.
  Returns True when this call put the card into play. }
function TFFMPEG_Player_Sync_Tool.Try_Start_Audio(Now_: Double): Boolean;
begin
  Result := False;
  if (not FAudioTrans.Ready) or (not FAudioTrans.isPrepare) then
      exit;
  if FAudioTrans.isPlaying then
    begin
      FAlignReady := True;
      exit(True);
    end;
  if Audio_Frag_Order.Num <= 0 then
      exit;
  if (FAudioRetryTick <> 0) and (GetTimeTick - FAudioRetryTick < C_Audio_Retry_Ms) then
      exit;

  while (Audio_Frag_Order.Num > 1) and
    (Audio_Frag_Order.Current^.Data.PTS + C_Start_Tolerance < Now_ + FAudioDelay) do
    begin
      Audio_Frag_Order.Next;
      inc(FDropped_Audio);
    end;

  FCalibration_Audio_PTS := Audio_Frag_Order.Current^.Data.PTS;
  { AudioDelay positive takes the sound from later content without moving the
    clock: the base is shifted back by the same amount, so the master value at
    the switch is still Now_ and the picture does not jump. }
  FAudioBasePTS := FCalibration_Audio_PTS - FAudioDelay;
  FAudioLastPos := 0;
  FAudioStallTick := 0;
  FAudioTrans.Clear;
  { restart = True: the stream timeline must begin at zero again, because the
    clock base is (re)anchored here. A channel stopped by Stop() keeps its old
    position, and resuming from it would add the previous play time to the
    master clock. }
  if FAudioTrans.Play(True) then
    begin
      FAudioClock := True;
      FAlignReady := True;
      FAudioRetryTick := 0;
      FAudioFailLogged := False;
      Result := True;
      DoStatus('audio starts at %.3f s (master %.3f s, offset %.3f s)',
        [FAudioBasePTS, Now_, FAudioBasePTS - Now_]);
    end
  else
    begin
      FAudioRetryTick := GetTimeTick;
      if not FAudioFailLogged then
        begin
          FAudioFailLogged := True;
          DoStatus('audio start failed (%d), will retry', [BASS_ErrorGetCode]);
        end;
    end;
end;

function TFFMPEG_Player_Sync_Tool.Master_Time: Double;
var
  pos: Double;
begin
  { A starved sound card must not freeze the picture: while BASS reports
    stalled and the position has not moved for half a second, the wall clock
    takes over until data arrives again. }
  if FAudioClock and FAudioTrans.isPlaying then
    begin
      pos := FAudioTrans.Played_Seconds;
      if FAudioTrans.isWaiting then
        begin
          if (FAudioStallTick = 0) or (pos > FAudioLastPos + 0.001) then
              FAudioStallTick := GetTimeTick
          else if GetTimeTick - FAudioStallTick > 500 then
              FAudioClock := False;
        end
      else
          FAudioStallTick := 0;
      FAudioLastPos := pos;
      if FAudioClock then
          Result := FAudioBasePTS + pos
      else
          Result := FCalibration_Video_PTS + (GetTimeTick - FStartWall) * 0.001;
    end
  else
      Result := FCalibration_Video_PTS + (GetTimeTick - FStartWall) * 0.001;
  FLastMaster := Result;
end;

function TFFMPEG_Player_Sync_Tool.Audio_Lead_Seconds: Double;
begin
  Result := FAudioFedPTS - FLastMaster;
end;

function TFFMPEG_Player_Sync_Tool.Master_Seconds: Double;
begin
  Result := Master_Time();
end;

function TFFMPEG_Player_Sync_Tool.Update(raster: TRaster): Boolean;
var
  curr: Double;
  late: Double;
begin
  Result := False;

  if Raster_Frag_Order.Num <= 0 then
    begin
      { Audio only: feed the card, but Update still reports "no raster". }
      if FAudioTrans.Ready and (not FVideoTrans.Ready) then
        begin
          if not FAudioTrans.isPlaying then
              FAudioTrans.Play(False);
          if FAudioTrans.isPlaying then
            while Audio_Frag_Order.Num > 0 do
              begin
                FAudioTrans.Flush(Audio_Frag_Order.Current^.Data.AudioData);
                Audio_Frag_Order.Next;
              end;
        end;
      exit;
    end;

  if FRealTimeMode then
    begin
      raster.SwapInstance(Raster_Frag_Order.Current^.Data.VideoData);
      Raster_Frag_Order.Clear;
      Audio_Frag_Order.Clear;
      exit(True);
    end;

  if not FCalibration then
      StartPlayback();

  curr := Master_Time();

  { The sound card may join after the picture started: the first video frame is
    normally decoded before the first audio fragment exists, and a single
    failed BASS call must not silence the file. Try_Start_Audio() aligns the
    sound to whatever the master clock reads now, so joining late costs one
    40 ms window, not the whole clip. }
  if (not FAlignReady) and Try_Start_Audio(curr) then
      curr := Master_Time();

  { Fragments collected before the sound card started go to it now. }
  if FAlignReady and FAudioTrans.isPlaying then
    while Audio_Frag_Order.Num > 0 do
      begin
        FAudioTrans.Flush(Audio_Frag_Order.Current^.Data.AudioData);
        Audio_Frag_Order.Next;
      end;

  { A card that has received sound and still consumed nothing for a while will
    not recover by itself; drop the stream position and re-arm it at the
    current master, so a stalled device costs a gap instead of the rest of the
    clip. Fragments that are late by then are dropped by Try_Start_Audio. }
  if FAlignReady and FAudioTrans.isWaiting and
    (FAudioStallTick <> 0) and
    (GetTimeTick - FAudioStallTick > C_Audio_Restart_Ms) and
    (FAudioFedPTS > FLastMaster + 0.2) then
    begin
      DoStatus('sound card stalled at %.3f s, re-arming', [FAudioBasePTS + FAudioTrans.Played_Seconds]);
      FAudioTrans.Stop;
      FAlignReady := False;
      FAudioClock := False;
      FAudioRetryTick := 0;
      if Try_Start_Audio(curr) then
          curr := Master_Time();
    end;
  late := FSyncAccuracy;
  if late < C_Late_Drop then
      late := C_Late_Drop;

  while (Raster_Frag_Order.Num > 1) and
    (Raster_Frag_Order.Current^.Data.PTS < curr - late) do
    begin
      Raster_Frag_Order.Next;
      inc(FDropped_Video);
    end;

  if Raster_Frag_Order.Current^.Data.PTS <= curr + 0.005 then
    begin
      raster.SwapInstance(Raster_Frag_Order.Current^.Data.VideoData);
      Raster_Frag_Order.Next;
      Result := True;
    end;
end;

{----------------------- TFFMPEG_Player_Extract_Tool ------------------------}

constructor TFFMPEG_Player_Extract_Tool.Create(URL_: TPascalString);
begin
  Create(URL_, True);
end;

constructor TFFMPEG_Player_Extract_Tool.Create(URL_: TPascalString; RTSP_Used_TCP_: Boolean);
begin
  inherited Create;
  OnVideo := nil;
  OnAudio := nil;
  Enabled_Video := True;
  Enabled_Audio := True;
  FCodec_Stream_Pool := TCodec_Stream_Pool.Create;
  FDraining := False;
  { The switch starts at the library-wide default, so a program can turn GPU
    acceleration on for everything with one line. }
  FGPU_Requested := FFMPEG_GPU_Default;
  FGPU_Active := False;
  FGPU_Backend := 'software';
  Ready := OpenURL(URL_, RTSP_Used_TCP_);
end;

destructor TFFMPEG_Player_Extract_Tool.Destroy;
begin
  Close;
  DisposeObject(FCodec_Stream_Pool);
  inherited Destroy;
end;

function TFFMPEG_Player_Extract_Tool.OpenURL(URL_: TPascalString; RTSP_Used_TCP_: Boolean): Boolean;
var
  AV_Options: PPAVDictionary;
  tmp: Pointer;
  R: integer;
  i: integer;
  { FFmpeg on Windows takes a char* path as UTF-8; the ANSI accessor of
    TPascalString emits the system code page, which turns every non ASCII path
    into an EINVAL open failure. The path goes out as UTF-8. }
  p_buff: UTF8String;
  p: PAnsiChar;
begin
  Result := False;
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
          if RTSP_Used_TCP_ then
            begin
              av_dict_set(@AV_Options, 'rtsp_flags', '+prefer_tcp', 0);
              av_dict_set(@AV_Options, 'rtsp_transport', '+tcp', 0);
            end
          else
            begin
              av_dict_set(@AV_Options, 'rtsp_transport', 'udp', 0);
              av_dict_set(@AV_Options, 'min_port', '8000', 0);
              av_dict_set(@AV_Options, 'max_port', '20000', 0);
            end;

          R := avformat_open_input(@FFormatCtx, PAnsiChar(p), nil, @AV_Options);
          if AV_Options <> nil then
            begin
              av_dict_free(@AV_Options);
              AV_Options := nil;
            end;
          if R <> 0 then
            begin
              DoStatus('could not open URL %s: %s', [URL_.Text, av_err2str(R)]);
              exit;
            end;

          if avformat_find_stream_info(FFormatCtx, nil) < 0 then
            begin
              DoStatus('could not find stream information %s', [URL_.Text]);
              exit;
            end;

          if IsConsole then
              av_dump_format(FFormatCtx, 0, PAnsiChar(p), 0);

          FCodec_Stream_Pool.GPU := FGPU_Requested;
          FCodec_Stream_Pool.BuildCodec(FFormatCtx);

          { What the video decoders really got. A machine without usable
            hardware ends up in software, which is a normal outcome. }
          FGPU_Active := False;
          FGPU_Backend := 'software';
          for i := 0 to FCodec_Stream_Pool.Count - 1 do
              if FCodec_Stream_Pool[i]^.IsVideo and FCodec_Stream_Pool[i]^.GPU_Active then
                begin
                  FGPU_Active := True;
                  FGPU_Backend := FCodec_Stream_Pool[i]^.GPU_Backend;
                  break;
                end;

          for i := 0 to FCodec_Stream_Pool.Count - 1 do
            begin
              if (Current_Video = nil) and (FCodec_Stream_Pool[i]^.IsVideo) then
                  Current_Video := FCodec_Stream_Pool[i]
              else if (Current_Audio = nil) and (FCodec_Stream_Pool[i]^.IsAudio) then
                  Current_Audio := FCodec_Stream_Pool[i];
              if (Current_Video <> nil) and (Current_Audio <> nil) then
                  break;
            end;

          if (Current_Video = nil) and (Current_Audio = nil) then
            begin
              DoStatus('no decodable stream in %s', [URL_.Text]);
              exit;
            end;

          FPacket := av_packet_alloc();
          if FPacket = nil then
            begin
              DoStatus('av_packet_alloc failed');
              exit;
            end;

          Current_VideoStream_Time := 0;
          Current_AudioStream_Time := 0;
          Current_Video_Frame := 0;
          Current_Audio_Frame := 0;
          Current_Video_Packet_Num := 0;
          Current_Audio_Packet_Num := 0;
          FDraining := False;
          if Current_Video <> nil then
            begin
              Width := Current_Video^.CodecContext^.width;
              Height := Current_Video^.CodecContext^.height;
            end;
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

function TFFMPEG_Player_Extract_Tool.Is_Selected_Stream(Codec_Stream_: PCodec_Stream_): Boolean;
begin
  Result := False;
  if Codec_Stream_ = nil then
      exit;
  if Codec_Stream_^.IsVideo then
      Result := (Codec_Stream_ = Current_Video)
  else if Codec_Stream_^.IsAudio then
      Result := (Codec_Stream_ = Current_Audio);
end;

function TFFMPEG_Player_Extract_Tool.Publish(Codec_Stream_: PCodec_Stream_; Fire_Event: Boolean): TDecode_State;
begin
  if Codec_Stream_^.IsVideo then
    begin
      inc(Current_Video_Frame);
      Current_VideoStream_Time := Codec_Stream_^.Last_Time;
      if Fire_Event and Assigned(OnVideo) then
        try
            OnVideo(self, Codec_Stream_);
        except
            on e: Exception do
                DoStatus('OnVideo handler raised: %s', [e.Message]);
        end;
      Current_Video := Codec_Stream_;
      Width := Codec_Stream_^.Frame^.width;
      Height := Codec_Stream_^.Frame^.height;
      Result := dsVideo;
    end
  else
    begin
      inc(Current_Audio_Frame);
      Current_AudioStream_Time := Codec_Stream_^.Last_Time;
      if Fire_Event and Assigned(OnAudio) then
        try
            OnAudio(self, Codec_Stream_);
        except
            on e: Exception do
                DoStatus('OnAudio handler raised: %s', [e.Message]);
        end;
      Current_Audio := Codec_Stream_;
      Result := dsAudio;
    end;
end;

function TFFMPEG_Player_Extract_Tool.Receive_Stream(Codec_Stream_: PCodec_Stream_; Fire_Event: Boolean): TDecode_State;
var
  r: integer;
  t: Double;
begin
  Result := dsIgnore;
  if (Codec_Stream_^.CodecContext = nil) or (Codec_Stream_^.Frame = nil) or Codec_Stream_^.Drained then
      exit;
  r := avcodec_receive_frame(Codec_Stream_^.CodecContext, Codec_Stream_^.Frame);
  case r of
    0: begin
          if Codec_Stream_^.IsVideo then
              inc(Codec_Stream_^.Frame_Num);
          t := FrameTimeOf(Codec_Stream_^.Frame, Codec_Stream_^.Stream);
          { A raw elementary stream carries no timestamps at all: the frame
            arrives with PTS unset and FrameTimeOf answers -1. Feeding -1 to
            the sync tool made it show every frame immediately, so a 2 s
            clip played in well under a second and the progress bar stayed
            at zero. Rebuild a monotonic timeline from the frame counter
            and the frame rate, exactly as Z.FFMPEG.Reader does. Container
            timestamps are still preferred whenever they exist. }
          if t < 0 then
            begin
              t := Stream_Frame_Rate(Codec_Stream_^.Stream);
              if t > 0 then
                  t := Codec_Stream_^.Frame_Num / t
              else
                  t := 0;
            end;
          Codec_Stream_^.Last_Time := t;
          Result := Publish(Codec_Stream_, Fire_Event);
        end;
    AVERROR_EAGAIN: ;
    AVERROR_EOF: Codec_Stream_^.Drained := True;
    else DoStatus('receive_frame failed on stream %d: %s', [Codec_Stream_^.StreamIndex, av_err2str(r)]);
  end;
end;

function TFFMPEG_Player_Extract_Tool.ReadFrameInternal(Fire_Event: Boolean): TDecode_State;
var
  i: integer;
  p: PCodec_Stream_;
  r: integer;
begin
  Result := dsError;
  if (FFormatCtx = nil) or (FPacket = nil) then
      exit;

  while True do
    begin
      { Poll every enabled decoder before reading: one packet can carry several
        frames and the old loop returned only one of them. }
      for i := 0 to FCodec_Stream_Pool.Count - 1 do
        begin
          p := FCodec_Stream_Pool[i];
          if p^.IsVideo and (not Enabled_Video) then
              continue;
          if p^.IsAudio and (not Enabled_Audio) then
              continue;
          if not Is_Selected_Stream(p) then
              continue;
          Result := Receive_Stream(p, Fire_Event);
          if Result in [dsVideo, dsAudio] then
              exit;
        end;

      if FDraining then
          exit(dsError);

      r := av_read_frame(FFormatCtx, FPacket);
      if r < 0 then
        begin
          if r <> AVERROR_EOF then
              DoStatus('av_read_frame failed: %s', [av_err2str(r)]);
          FDraining := True;
          for i := 0 to FCodec_Stream_Pool.Count - 1 do
            begin
              p := FCodec_Stream_Pool[i];
              if p^.IsVideo and (not Enabled_Video) then
                  continue;
              if p^.IsAudio and (not Enabled_Audio) then
                  continue;
              if not Is_Selected_Stream(p) then
                  continue;
              if not p^.Sent_EOF then
                begin
                  p^.Sent_EOF := True;
                  avcodec_send_packet(p^.CodecContext, nil);
                end;
            end;
          continue;
        end;

      p := nil;
      for i := 0 to FCodec_Stream_Pool.Count - 1 do
        if FCodec_Stream_Pool[i]^.StreamIndex = FPacket^.stream_index then
          begin
            p := FCodec_Stream_Pool[i];
            break;
          end;

      if p = nil then
        begin
          av_packet_unref(FPacket);
          continue;
        end;

      if p^.IsVideo and (not Enabled_Video) then
        begin
          av_packet_unref(FPacket);
          continue;
        end;
      if p^.IsAudio and (not Enabled_Audio) then
        begin
          av_packet_unref(FPacket);
          continue;
        end;
      if not Is_Selected_Stream(p) then
        begin
          av_packet_unref(FPacket);
          continue;
        end;

      { Count only packets that actually reached a decoder, so the numbers
        describe the selected streams and not every track in the file. }
      if p^.IsVideo then
          inc(Current_Video_Packet_Num)
      else
          inc(Current_Audio_Packet_Num);

      r := avcodec_send_packet(p^.CodecContext, FPacket);
      av_packet_unref(FPacket);
      if (r < 0) and (r <> AVERROR_EAGAIN) then
          DoStatus('send_packet failed on stream %d: %s', [p^.StreamIndex, av_err2str(r)]);
    end;
end;

function TFFMPEG_Player_Extract_Tool.ReadAndDecodeFrame(): TDecode_State;
begin
  try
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
  FCodec_Stream_Pool.Clean;
  if FPacket <> nil then
      av_packet_free(@FPacket);
  if FFormatCtx <> nil then
      avformat_close_input(@FFormatCtx);

  FFormatCtx := nil;
  FPacket := nil;
  Current_Video := nil;
  Current_Audio := nil;
  Width := 0;
  Height := 0;
  Current_VideoStream_Time := 0;
  Current_AudioStream_Time := 0;
  Current_Video_Frame := 0;
  Current_Audio_Frame := 0;
  Current_Video_Packet_Num := 0;
  Current_Audio_Packet_Num := 0;
  FDraining := False;
  Ready := False;
end;

function TFFMPEG_Player_Extract_Tool.Get_VideoStream_Fit(Width_, Height_: TGeoFloat): TVideoStream_Size_Pool;
var
  i: integer;
  p: PCodec_Stream_;
  W_, H_: TGeoFloat;
begin
  Result := TVideoStream_Size_Pool.Create;
  if FFormatCtx = nil then
      exit;
  for i := 0 to FCodec_Stream_Pool.Count - 1 do
    begin
      p := FCodec_Stream_Pool[i];
      if not p^.IsVideo then
          continue;
      if (p^.CodecContext^.width <= 0) or (p^.CodecContext^.height <= 0) then
          continue;
      W_ := Width_;
      H_ := Height_;
      if W_ <= 0 then
          W_ := p^.CodecContext^.width;
      if H_ <= 0 then
          H_ := p^.CodecContext^.height;
      Result.Add(FitRect(p^.CodecContext^.width, p^.CodecContext^.height, RectV2(0, 0, W_, H_)));
    end;
end;

function TFFMPEG_Player_Extract_Tool.VideoTotal: Double;
var
  d: Double;
  st: PAVStream;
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
  { Some containers leave the format duration unset while the stream knows it.
    Read the stream value directly: CurrentVideoStream_Total_Frame asks
    VideoTotal, so calling it here would recurse. A raw elementary stream has
    no duration anywhere and the answer stays 0 - same as Player1 and ffprobe. }
  if (Current_Video <> nil) then
      st := Current_Video^.Stream
  else
      st := nil;
  if (st <> nil) and (st^.duration <> AV_NOPTS_VALUE) then
    begin
      d := st^.duration * av_q2d(st^.time_base);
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
  if (Current_Video = nil) or (Current_Video^.Stream = nil) then
      exit;
  Result := Current_Video^.Stream^.nb_frames;
  if Result > 0 then
      exit;
  psf := CurrentVideoStream_PerSecond_Frame();
  if Current_Video^.Stream^.duration <> AV_NOPTS_VALUE then
      d := Current_Video^.Stream^.duration * Current_Video^.TB
  else
      d := VideoTotal;
  if (d > 0) and (psf > 0) then
      Result := Round(d * psf);
end;

function TFFMPEG_Player_Extract_Tool.CurrentVideoStream_PerSecond_Frame(): Double;
begin
  Result := 0;
  if (Current_Video <> nil) and (Current_Video^.Stream <> nil) then
      Result := Stream_Frame_Rate(Current_Video^.Stream);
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
  if (Current_Audio = nil) or (Current_Audio^.Stream = nil) then
      exit;
  Result := Current_Audio^.Stream^.nb_frames;
  if Result > 0 then
      exit;
  psf := CurrentAudioStream_PerSecond_Frame();
  if Current_Audio^.Stream^.duration <> AV_NOPTS_VALUE then
      d := Current_Audio^.Stream^.duration * Current_Audio^.TB
  else
      d := AudioTotal;
  if (d > 0) and (psf > 0) then
      Result := Round(d * psf);
end;

function TFFMPEG_Player_Extract_Tool.CurrentAudioStream_PerSecond_Frame(): Double;
begin
  Result := 0;
  if (Current_Audio = nil) or (Current_Audio^.Stream = nil) then
      exit;
  if (Current_Audio^.CodecContext <> nil) and (Current_Audio^.CodecContext^.sample_rate > 0) then
      Result := Current_Audio^.CodecContext^.sample_rate
  else
    with Current_Audio^.Stream^.r_frame_rate do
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


