unit Z.FFMPEG.Player3;

{ ****************************************************************************** }
{ * FFmpeg player, Z MiniAudio output                                          * }
{ ****************************************************************************** }
(*
 * A self contained player: it does not use Z.FFMPEG.Player2 and therefore does
 * not link Z.Sound.Bass.API - no bass dll is loaded, not even optionally. The
 * demuxing, decoding, colour conversion and per-stream codec state live in this
 * unit and speak only to FFmpeg; the sound card is the native Z MiniAudio port
 * (X:\Render\MiniAudio).
 *
 *   1. TFFMPEG_Player_Extract_Tool / TCodec_Stream_Pool /
 *      TFFMPEG_Player_Video_Transform - the decoding half, same contract as
 *      Player2 so a caller can switch units. The audio side of a stream keeps
 *      its swr converter but no player state: decoded PCM is handed to the
 *      MiniAudio device instead of being pushed into BASS.
 *   2. TFFMPEG_MiniAudio_Device - the audio output. It owns the decoded PCM
 *      queue, converts every decoded frame to 44.1 kHz stereo float with swr,
 *      and hands frames to a MiniAudio playback device through its data
 *      callback. The device pulls; the callback never blocks on the decoder
 *      and never allocates.
 *   3. TFFMPEG_Player_Sync_Tool3 - the clock. Media time is
 *      `AudioBasePTS + frames played / 44100` while the device runs, and the
 *      wall clock anchored at the first shown frame otherwise. The sound card
 *      joins the picture through Try_Start_Audio(); the picture is anchored
 *      first and the sound is aligned to the master when it starts, so the
 *      first Update arriving before the first audio fragment can no longer
 *      silence the file (the defect fixed in Player2 on 2026-12-13).
 *
 * Differences from Player2 that matter to a caller:
 *
 *   * AudioTrans is a TFFMPEG_MiniAudio_Device; it reports Sound_Ready (a
 *     real playback device was opened) separately from Ready (the stream has
 *     a converter). A machine without a sound card falls back to the Null
 *     backend, Sound_Ready is False and the picture runs on the wall clock -
 *     the same behaviour as a file without sound.
 *   * Played_Seconds counts frames the device asked for, silence included,
 *     so a dropout slows nothing down; Silent_Frames tells how many of them
 *     were silence, i.e. how much the decoder fell behind.
 *   * RealTimeMode is video only: the sound path is skipped there, exactly as
 *     in Player2, and the diagnostics hold the fragment PTS instead of a clock.
 *)

{ FPC 3.2.2 accepts one $MODE directive per file, so this unit asks for
  Delphi mode exactly like the Z.MiniAudio units do: it defines
  FPC_DELPHI_MODE and lets Z.Define.inc perform the single switch. A local
  $MODE block here made the unit uncompilable with FPC 3.2.2. }

{$DEFINE FPC_DELPHI_MODE}

{$I Z.Define.inc}

interface

uses SysUtils, Math,
{$IFDEF FPC}
  Z.FPC.GenericList,
{$ENDIF FPC}
  Z.Core, Z.PascalStrings, Z.UPascalStrings, Z.UnicodeMixedLib,
  Z.MemoryStream, Z.MemoryRaster,
  Z.Geometry2D,
  Z.Status,
  Z.MiniAudio.Types, Z.MiniAudio.Device, Z.MiniAudio.Utils,
  Z.FFMPEG, Z.FFMPEG.GPU;

const
  { The client format asked from MiniAudio; the backend converts to whatever
    the endpoint likes. 44.1 kHz stereo float is what swr produces here. }
  C3_Out_Rate = 44100;
  C3_Out_Channels = 2;
  C3_Out_Sample_Size = 4; // AV_SAMPLE_FMT_FLT
  C3_Frame_Bytes = C3_Out_Channels * C3_Out_Sample_Size;
  { Pacing limits, same meaning as in Player2: how far behind the master a
    frame may be before it is dropped, how far decoded sound may run ahead
    (memory guard only - ahead is future sound, not stale sound), and the
    window used to line the sound up with the picture. }
  C3_Late_Drop = 0.20;
  C3_Max_Audio_Lead = 10.0;
  C3_Start_Tolerance = 0.04;
  C3_Audio_Retry_Ms = 100;
  C3_Max_Queued_Audio = 1024;
  C3_Audio_Restart_Ms = 750;
  { Periodic drift inspection. The player compares, on a fixed cadence, where
    the sound really is against where the picture really is, so a small error
    can never accumulate into a permanent offset on a long film or a channel
    that is watched for hours. }
  C3_Drift_Period_Ms = 3000;   // one inspection every 3 s
  C3_Drift_Soft = 0.060;       // above this: bend the clock rate (slew)
  C3_Drift_Hard = 0.250;       // above this: move the clock onto the sound
  C3_Slew_Window = 2.0;        // seconds the slew is allowed to take
  C3_Slew_Max = 0.04;          // never run the clock faster/slower than +-4 %
  { Without a card the picture owns the clock and the sound queue is the only
    observable: the lead of the newest fragment over the clock must stay where
    it started. More than this much change turns into a rate correction. }
  C3_Lead_Drift = 0.080;

  { Live streams change the rules: the clock may never stop and buffered media
    must be thrown away when it falls behind the live edge.
      C3_Jump_Back      - a timestamp this far behind the previous one is a new
                          timeline (a reconnected source), not a late frame.
      C3_Jump_Fwd       - a timestamp this far ahead is a gap the decoders
                          cannot cross; the clock is moved to the new value.
      C3_Audio_Late     - a sound fragment older than this is stale and is
                          skipped, so the sound rejoins the live edge instead
                          of running seconds behind the picture.
      C3_Live_Max_Lead  - in live mode the sound may never run further ahead
                          than this; beyond it fragments are dropped, which
                          keeps memory and latency bounded.
      C3_Show_Margin    - a frame is shown as soon as its timestamp is within
                          this distance of the clock.
      C3_Stall_Release_Ms - a device that consumes nothing for this long gives
                          the clock back to the wall.
      C3_Cand_Window    - fragments whose timestamps lie within this distance of
                          a candidate timeline belong to it.
      C3_Cand_Hits      - a jump is obeyed only after this many fragments in a
                          row carry the new timeline: one datagram with a stray
                          timestamp, or a second stream leaking onto the same
                          socket, would otherwise re-anchor the clock forever.
      C3_Live_Resync    - in live mode the clock is moved to the media once the
                          gap grows beyond this, instead of dropping the media. }
  C3_Jump_Back = 0.30;
  C3_Jump_Fwd = 2.00;
  C3_Audio_Late = 0.15;
  C3_Live_Max_Lead = 2.00;
  C3_Show_Margin = 0.005;
  { A seek holds the clock on the requested time until a picture of the new
    position is shown. A decoder that never produces one (a broken file, a
    codec that refuses to restart) must not leave the clock frozen for good:
    after this long the hold is released and the session continues the normal
    way. }
  C3_Seek_Settle_Ms = 3000;
  { Pictures queued before the hold is released on a machine without a card.
    Two frames are not enough: the decoder is still walking from the key frame,
    and letting the clock go then made the picture visibly trail for a second
    (measured -453 ms). Twelve frames is two fifths of a second of buffer, and
    the queue is also required to start at the requested place. }
  C3_Seek_Queue_Frames = 12;
  C3_Stall_Release_Ms = 500;
  C3_Cand_Window = 1.00;
  C3_Cand_Hits = 3;
  C3_Live_Resync = 1.00;
  { Sound queued before the device starts: the lead that keeps the clock away
    from the source edge, so the picture is not chronically late. }
  C3_Audio_Prebuffer = 0.45;
  { Default read timeout of a live source: a socket that delivers nothing for
    three seconds is reported as an error so the caller can reconnect. }
  C3_Live_Read_Timeout_Ms = 3000;
  { No media for this long means the source has a hole, not a slow frame: the
    clock is frozen instead of being advanced through it. }
  C3_Starve_Freeze_Ms = 250;
  { A card that keeps asking for frames while none of them carry sound is fed
    nothing: the media position (sound that really played) then stands still.
    That is counted and reported, never acted upon - the clock runs on played
    frames, silence included, so a starved card no longer stops the picture.
    The counter stays because the gap is worth knowing about. }
  C3_Audio_Starve_Ms = 500;
  { How far the clock of a file may run past the newest decoded picture before
    the picture side pulls it back. The queue holds at most 48 frames (1.6 s),
    so a healthy clock sits below the newest picture; anything beyond this is
    the clock that diverged, not the source, and a clock ahead of every queued
    picture leaves the window frozen while the sound plays on (measured: a
    starve hand-back jumped the clock 33 s forward and the picture sat still).
    This is the periodic safety net the user asked for. }
  C3_Clock_Lead_Max = 2.00;
  { A restarted device may only join while its sound starts this close to the
    clock. After a starve the reader kept running and the newest fragment can
    sit a second or more ahead of a picture that paced itself; starting the
    device then dragged the clock forward and jumped the picture (measured
    1.45 s). Waiting for the clock to reach that fragment costs silence for the
    same second, but the picture never jumps - the user's rule is that the
    window must keep moving, and a short silence is the cheaper of the two. }
  C3_Audio_Start_Max_Lead = 0.50;
  { How far the sound content may sit past the device play position before the
    content base is re-based. Only a real hole qualifies: after a gap the
    surviving fragments start seconds ahead of where the device is playing, and
    without this the panel and the a/v reading stayed wrong by the length of the
    hole for the rest of the film (measured 2.5 s after a 3 s gap). It must stay
    well above a healthy pre-buffer (about 0.2-0.4 s), or ordinary buffering
    would be silently relabelled as sync: a slow device accumulates a little
    every second, and re-basing at half a second hid exactly that. }
  C3_Audio_Content_Rebase = 1.50;
  { Two timeline breaks closer than this mean the socket delivers two streams
    at once and only a reopen can settle it. }
  C3_Break_Storm_Window_Ms = 3000;
  { A live picture that stays this far from the clock for this long means the
    sync is lost for good on this socket, not for one frame. }
  C3_Lock_Lost = 1.00;
  C3_Lock_Lost_Ms = 600;
  { A live timeline that steps back this far is a restarted source, not jitter. }
  C3_Reopen_After_Jump = 2.00;

type
  { The decoding half, same shape as in Player2 so a caller can move between
    the two units: one record per stream in the container, a pool that owns
    them, and the video transform that produces BGRA rasters. }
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
    { Set once the first key packet of this stream reached the decoder. A live
      source is joined in the middle of a GOP more often than not, and an h264
      decoder fed slices without their parameter set throws away everything
      until the next IDR. }
    Key_Seen: Boolean;
    Key_Skips: Integer;        // packets skipped while waiting for a key packet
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
    FAbort_Flag: Integer;         // set by Abort_Read, read by libav
    FRead_Timeout_Ms: Integer;    // 0 = wait forever (a file never stalls)
    FLive: Boolean;
    FLast_Read_Result: Integer;
    FContainer_Video_Streams: Integer; // video streams the container declares
    FCodec_Error_Log_Num: Integer;
    function Try_Open_URL(URL_: TPascalString; RTSP_Used_TCP_: Boolean): Boolean;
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

    { True when the URL is a network source (udp://, rtsp://, rtmp://, http://
      ...), which is what "live" means here: no duration, a timestamp base the
      server chose, and a socket that can go quiet at any moment. }
    property Live: Boolean read FLive;
    { Read timeout of a live source in milliseconds. A silent socket makes
      av_read_frame fail with an error instead of blocking the decode thread
      forever, which is what lets the caller notice a disconnect. Ignored for
      files. }
    property Read_Timeout_Ms: Integer read FRead_Timeout_Ms write FRead_Timeout_Ms;
    { The raw result of the last av_read_frame: AVERROR_EOF (a file that ended),
      AVERROR_EXIT (Abort_Read was called) or a network error. }
    property Last_Read_Result: Integer read FLast_Read_Result;

    constructor Create(URL_: TPascalString); overload;
    constructor Create(URL_: TPascalString; RTSP_Used_TCP_: Boolean); overload;
    destructor Destroy; override;
    function OpenURL(URL_: TPascalString; RTSP_Used_TCP_: Boolean): Boolean;
    { Opens the same URL again on a fresh context. A reconnected live source
      usually brings a new program map (different PIDs) and a new timestamp
      base; reusing the old context cannot follow either, so a caller that sees
      an error reopens instead of assuming the file simply ended. }
    function Reopen: Boolean;
    { Makes a blocking av_read_frame return at once. Call before closing a live
      source from another thread. }
    procedure Abort_Read;
    procedure Clear_Abort;
    { Moves the container to the key frame at or before Seconds_ and forgets
      everything the decoders had buffered. Only a file can be moved: a live
      source has no timeline to move to and the server decides what comes next,
      so this returns False there and the player keeps playing.

      The decoder still walks from that key frame to the requested time; Sync
      sets its clock to the requested value, so the pictures in between are
      skipped instead of shown. }
    function Seek_To(Seconds_: Double): Boolean;
    { Throws away the frames a decoder has already been fed but not yet
      produced. A timeline break needs this: without it the old timeline keeps
      coming out of the decoder for a second or two and fills the caller's
      queues with frames that belong to a stream that no longer exists. }
    procedure Flush_Decoders;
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

  TMem64_Order_Decl = TOrderStruct<TMem64>;

  TMem64_Order = class(TMem64_Order_Decl)
  public
    procedure DoFree(var Data: TMem64); override;
  end;

  { ---------------------------------------------------------------------- }
  { Sound card output                                                       }
  { ---------------------------------------------------------------------- }
  TFFMPEG_MiniAudio_Device = class(TCore_Object_Intermediate)
  private
    FPlayer: TFFMPEG_Player_Extract_Tool;
    FReady: Boolean;              // the stream has an audio decoder with a converter
    FSound_Ready: Boolean;        // a playback device really opened (not Null)
    FPrepared: Boolean;
    FPlaying: Boolean;
    FBackend: string;
    FContext: TmaContext;
    FDevice: TmaDevice;
    FQueue: TMem64_Order;         // decoded PCM waiting for the callback
    FLock: TCritical;
    FCurFrag: TMem64;             // fragment the callback is in the middle of
    FCurPos: Int64;
    FBuff: TMem64;                // swr output scratch, owned by the decoder side
    FFrames: Int64;               // frames the device asked for, silence included
    FSilentFrames: Int64;         // of those, frames filled with silence
    FMediaFrames: Int64;          // of those, frames that carried sound
    FLastStarved: Boolean;
    FUnderruns: Int64;
    { The device is the Null backend: it consumes frames in real time but makes
      no sound, because this machine has no playback endpoint. The clock it
      drives is still a real measurement of the audio track. }
    FNull_Clock: Boolean;
    procedure Lock; inline;
    procedure UnLock; inline;
    function Take_Next_Fragment: Boolean;
    procedure Data_Callback(aUserData: Pointer; aOutput, aInput: Pointer; aFrameCount: ma_uint32);
    function Output_Capacity_Samples: Integer;
    function Convert_To_Buffer(Input: PCodec_Stream_): Integer;
  public
    { ma_backend_count = automatic (the port's preference list). Set before
      the device is prepared, e.g. ma_backend_null to exercise the no-sound
      path on a machine that has a card. }
    Backend_Override: ma_backend;
    constructor Create(Player_: TFFMPEG_Player_Extract_Tool);
    destructor Destroy; override;

    property Ready: Boolean read FReady;
    property Sound_Ready: Boolean read FSound_Ready;
    property Prepared: Boolean read FPrepared;
    property Backend: string read FBackend;
    { The device is a Null clock: it runs in real time and drives the media
      clock, but no sound leaves the machine. }
    property Null_Clock: Boolean read FNull_Clock;

    function Prepare: Boolean;
    { Chooses the backend before Prepare; ignored once a device exists. }
    procedure Set_Backend(aBackend: ma_backend);
    function Play(restart_: Boolean): Boolean;
    { Stop, but keep the queued fragments and the position inside the one being
      played. A paused player resumes on the exact sample it stopped on, which
      is what keeps the sound in step with the frozen picture. }
    procedure Suspend;
    { Restart after Suspend without resetting the counters. }
    function Resume_Play: Boolean;
    procedure Stop;
    function isStop: Boolean;
    function isPrepare: Boolean;
    function isPlaying: Boolean;
    { True when the last callback had to fill with silence: the card is starved
      right now. }
    function isWaiting: Boolean;

    procedure TransformTo(Input: PCodec_Stream_; Output_: TMem64);
    function FlushFrame(Input: PCodec_Stream_): Integer;
    procedure Flush(p: PByte; siz: Integer); overload;
    procedure Flush(Mem_: TMem64); overload;
    procedure Clear;

    function Played_Seconds: Double;
    { Media time the card has really played since it started: silence is not
      counted, so the value stalls while the source stalls. }
    function Media_Seconds: Double;
    property Frames_Played: Int64 read FFrames;
    property Silent_Frames: Int64 read FSilentFrames;
    property Underruns: Int64 read FUnderruns;
  end;

  { ---------------------------------------------------------------------- }
  { Clock and pacing                                                        }
  { ---------------------------------------------------------------------- }
  { One clock for files and for live sources.

    The clock is expressed in the media time base of the source (the same
    numbers that arrive in the fragments), so a stream that starts at 5.6 s or
    at 90000 ticks simply anchors there instead of being shifted to zero.

    Three rules make live sources work:
      1. a sound track, when present, owns the clock, because the device knows
         exactly how much it consumed; the wall clock is only a continuation
         for the moments the device is not playing;
      2. a timestamp that moves backwards (a reopened source, a server that
         restarts its base) is a new timeline, so everything queued is dropped
         and the clock is anchored at the new value instead of chasing it;
      3. nothing is allowed to lag: picture frames and sound fragments older
         than the clock are skipped, so a network gap costs the frames of the
         gap and never turns into a permanent offset. }
  TFFMPEG_Player_Sync_Tool3 = class(TCore_Object_Intermediate)
  protected
    FAudioDelay: Double;
    FSyncAccuracy: Double;
    FVideoTrans: TFFMPEG_Player_Video_Transform;
    FAudioTrans: TFFMPEG_MiniAudio_Device;
    FRealTimeMode: Boolean;
    FLive_Mode: Boolean;
    FVideo_Codec_Stream, FAudio_Codec_Stream: PCodec_Stream_;
    FSerialized_Tool: TRasterSerialized;
    FAuto_Write_Serialized: Boolean;
    procedure SetRealTimeMode(const Value: Boolean);
    procedure Set_Live_Mode(const Value: Boolean);
    procedure Set_Serialized_Tool(const Value: TRasterSerialized);
    procedure Set_Auto_Write_Serialized(const Value: Boolean);
  private
    FAnchored: Boolean;            // the clock has a media base
    FBase_PTS: Double;             // media PTS the clock was anchored at
    FAnchor_Tick: TTimeTick;       // wall tick of that anchor
    FClock_Media: Double;          // last value the clock handed out
    FClock_Tick: TTimeTick;        // wall tick matching FClock_Media
    FAudio_Base_PTS: Double;       // media PTS the device counts from
    { The clock needs its own base, separate from the sound position. They are
      equal in a healthy run and only part company when the sound content has
      to be skipped: after a sound hole the fragments that arrive are seconds
      past where the device is playing, they are dropped as late, and the
      remaining content starts further on. Moving FAudio_Base_PTS then would
      move the clock and jump the picture; moving this one only corrects what
      the panel calls "sound position", which is exactly the difference. }
    FClock_Base_PTS: Double;
    FAudio_Clock: Boolean;         // the device owns the clock right now
    FAlign_Ready: Boolean;         // sound was aligned to the picture
    FAudio_Last_Pos: Double;
    FAudio_Stall_Tick: TTimeTick;
    { Sound really played, watched separately from the frames the card asked
      for. A card that receives nothing but silence still consumes frames, so
      FAudio_Last_Pos keeps moving while the media position stands still. }
    FAudio_Media_Pos: Double;
    FAudio_Media_Tick: TTimeTick;
    FAudio_Starve_Num: Int64;
    { Rate limit for the "start held back" line: the check runs every round. }
    FAudio_Start_Log: TTimeTick;
    { Set while the clock has been taken away from a device that was playing
      nothing but silence. The wall must then time the picture - the device
      path would freeze it, because the media position it counts is not moving.
      Cleared when sound flows again in Process. }
    FAudio_Starve_Wall: Boolean;
    FAudio_Retry_Tick: TTimeTick;
    FAudio_Fail_Logged: Boolean;
    FAudio_Fed_PTS: Double;        // media PTS of the newest fragment fed
    FMax_Audio_Lead: Double;       // memory guard (file) / latency cap (live)
    FVideo_Seen, FAudio_Seen: Boolean;
    FVideo_In_PTS, FAudio_In_PTS: Double;
    { Highest media timestamp that reached the pipeline, and when it did. A
      clock allowed to run past them walks into a hole where no media exists:
      whatever arrives next is then shown "late" against a clock that waited
      for nothing. }
    FLast_Media_PTS: Double;
    FLast_Media_Tick: TTimeTick;
    // A timestamp jump is not obeyed until the same new timeline repeats:
    // a datagram can carry one stray timestamp, and two streams muxed onto
    // one socket alternate forever.  Three fragments in a row prove a jump.
    FCand_Valid: Boolean;
    FCand_PTS: Double;
    FCand_Hits: Integer;
    { Two timeline breaks within a few seconds mean the socket is delivering
      two different streams at once: the demuxer of an mpegts feed reorders by
      timestamp, so the buffered tail of the old stream keeps interleaving with
      the new one and every re-anchor is fought by data of the other timeline.
      No amount of re-anchoring settles that - the session has to be reopened
      on a fresh socket, which is what Needs_Reopen tells the caller. }
    FBreak_Storm: Boolean;
    FLast_Break_Tick: TTimeTick;
    FLock_Lost_Tick: TTimeTick;
    { Periodic drift correction. The wall clock is allowed to run a little fast
      or slow while a correction is in flight, that is how a 60 ms error is
      removed without the viewer seeing a jump. }
    FClock_Rate: Double;
    FDrift_Tick: TTimeTick;
    FDrift_Fix_Num: Int64;
    FDrift_Last: Double;
    FDrift_Worst: Double;
    { Test and diagnostic switch: let the Null clock own the media time, even
      though it is not a real card. It makes the drift inspector runnable on a
      machine without any endpoint, which is the only way to prove here that
      the correction really acts instead of only compiling. }
    FForce_Device_Clock: Boolean;
    { Reference lead used by the drift inspector on a machine without a card:
      the distance between the newest sound fragment and the clock is a closed
      loop, and a slow change of it is exactly the long term drift that must
      not be allowed to accumulate over a two hour film. }
    FLead_Ref: Double;
    FLead_Valid: Boolean;
    FLead_Warned: Boolean;
    FPaused: Boolean;
    { True between a seek and the first picture of the new position: the clock
      stands at the requested time instead of walking on, so the pictures the
      decoder has to cross (key frame -> target) are skipped rather than all
      being shown late. Cleared when a picture is presented. }
    FSeek_Settle: Boolean;
    FSeek_Tick: TTimeTick;
    { Frames the sound device had played when the jump was issued. Compared
      against the live counter: a change means the device is running on the new
      position, which is what the picture waits for. }
    FSeek_Audio_Frames: Int64;
    { The position the jump asked for. Used with the queue: the hold is only
      worth releasing once the frames waiting in it start at the requested
      place, not at the key frame the demuxer happened to land on. }
    FSeek_To: Double;
    FDropped_Video: Int64;
    FDropped_Audio: Int64;
    FBreaks: Int64;
    FShown_PTS: Double;
    FShown_Master: Double;
    { Watchdog counters, written by Update and read by any thread that wants to
      know whether the picture side is still alive. They answer two separate
      questions that used to be guessed from the outside: is Update being called
      at all (the player loop runs), and has a picture been presented recently
      (the clock lets frames through). A frozen picture with a running loop is a
      clock or queue fault; a frozen Update count is a stuck caller. }
    FUpdate_Calls: Int64;
    FShow_Count: Int64;
    FLast_Show_Tick: TTimeTick;
    FOut_Width, FOut_Height: TGeoFloat;
    FBackend_Override: ma_backend;
    function Clock_Time(): Double;
    procedure Anchor_At(const PTS_: Double);
    procedure Reset_Clock();
    procedure Re_Anchor(const PTS_: Double; const Reason_: string);
    function Confirm_Jump(const PTS_: Double): Boolean;
    procedure Note_Video_Input(const PTS_: Double);
    function Note_Audio_Input(const PTS_: Double): Boolean;
    procedure Check_Drift();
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
    { Called after the source was reopened. Forgets the old timeline, drops
      whatever is queued and stops the sound device, so the first fragment of
      the new session anchors a new clock. }
    procedure Restart(const Reason_: string = '');
    { Called after the source was reopened. On top of Restart this rebuilds the
      two helpers that cache per-stream state (the BGRA transform and the sound
      device), because a reopened container brings new decoder records and the
      old pointers would dangle. }
    procedure Attach_Player(New_Player: TFFMPEG_Player_Extract_Tool; const Reason_: string = '');
    function Update(raster: TRaster): Boolean;
    { Freeze / resume the media clock. A paused picture must not let the clock
      run on: the frames read after a resume would all be stale and the viewer
      would skip the whole pause. The caller stops reading while paused; this
      only makes sure the clock stands still too. }
    procedure Pause;
    procedure Resume;
    { Moves playback to Seconds_ in the same source. Only a file: the caller
      asks, the queues are thrown away, the device is stopped and the clock is
      put on the requested time before the first picture of the new position is
      decoded. A paused player stays paused after the jump. }
    function Seek_To(Seconds_: Double): Boolean;
    property Paused: Boolean read FPaused;
    property Live_Mode: Boolean read FLive_Mode write Set_Live_Mode;
    property RealTimeMode: Boolean read FRealTimeMode write SetRealTimeMode;
    property VideoTrans: TFFMPEG_Player_Video_Transform read FVideoTrans;
    property AudioTrans: TFFMPEG_MiniAudio_Device read FAudioTrans;
    property Serialized: TRasterSerialized read FSerialized_Tool write Set_Serialized_Tool;
    property Serialized_Tool: TRasterSerialized read FSerialized_Tool write Set_Serialized_Tool;
    property Auto_Write_Serialized: Boolean read FAuto_Write_Serialized write Set_Auto_Write_Serialized;
    { How far decoded sound may run ahead of the clock. Ten seconds for a file
      (memory guard only, ahead is future sound), two seconds for a live
      source, where ahead means latency the viewer can feel. }
    property Max_Audio_Lead: Double read FMax_Audio_Lead write FMax_Audio_Lead;
    { Diagnostics. }
    property Dropped_Video_Frames: Int64 read FDropped_Video;
    property Dropped_Audio_Fragments: Int64 read FDropped_Audio;
    { How many timeline breaks (reconnects, base changes, seeks) were handled. }
    property Timeline_Breaks: Int64 read FBreaks;
    property Anchored: Boolean read FAnchored;
    { True when two timeline breaks came so close together that the socket is
      delivering two streams at once. Nothing inside this object can settle
      that: the caller has to Reopen the source and Attach_Player again. The
      flag stays set until the next Attach_Player/Restart. }
    property Needs_Reopen: Boolean read FBreak_Storm;
    { Wall time the clock has moved past the newest decoded sound fragment.
      Negative while sound is ahead of the clock (the normal state); a value
      that keeps growing means the audio track of the source stopped. }
    function Audio_Gap_Seconds: Double;
    { Media time of the last frame Update delivered and the master value it was
      tested against. Their difference is the A/V error of that presentation. }
    property Shown_PTS: Double read FShown_PTS;
    property Shown_Master: Double read FShown_Master;
    { How many times Update has run and how many pictures it has presented, plus
      when the last one went to the screen. A caller that suspects a frozen
      picture can tell apart "no frames arriving" (both counters advance, the
      clock does not) from "the loop stopped" (Update_Calls itself stops). }
    property Update_Calls: Int64 read FUpdate_Calls;
    property Show_Count: Int64 read FShow_Count;
    property Last_Show_Tick: TTimeTick read FLast_Show_Tick;
    { Frame level accounting, the part that does not need a sound card.

      Audio_Play_PTS  - media time the sound has really reached (the device
                        consumed this many frames of real sound); without a
                        sound track, or without a device, it is the clock.
      Audio_Input_PTS - media timestamp of the newest sound fragment that
                        entered the queue.
      Video_Input_PTS - media timestamp of the newest picture that entered the
                        queue.

      Audio_Play_PTS against Shown_PTS is the presentation error. Audio_Input_PTS
      against Video_Input_PTS is the queue error: the two decoded streams must
      keep a constant distance (the audio prebuffer), and a value that drifts
      means the demuxer is feeding the two tracks out of step - a fact that is
      measurable on a machine that cannot play a single sample. }
    function Get_Audio_Play_PTS_: Double;
    property Audio_Play_PTS: Double read Get_Audio_Play_PTS_;
    { True when Audio_Play_PTS is a measurement (a real card is consuming
      frames) rather than a stand-in for the clock. }
    function Audio_Measured: Boolean;
    { True when the audio track is being consumed (a card, or the Null clock),
      so the queue drains. Says nothing about what can be heard. }
    function Audio_Running: Boolean;
    property Audio_Input_PTS: Double read FAudio_In_PTS;
    property Video_Input_PTS: Double read FVideo_In_PTS;
    function Data_Lag_Seconds: Double;
    { How many periodic corrections ran, and the worst presentation error ever
      seen by the inspector. Diagnostics for a long run. }
    property Drift_Fix_Num: Int64 read FDrift_Fix_Num;
    property Drift_Worst: Double read FDrift_Worst;
    property Drift_Last: Double read FDrift_Last;
    { How often the clock had to be taken away from a device that was feeding
      silence: the signal of a starved sound track, and the guard against the
      freeze described at C3_Audio_Starve_Ms. }
    property Audio_Starved_Num: Int64 read FAudio_Starve_Num;
    { Let the Null clock own the media time. Off by default: the Null backend
      runs on an OS timer and measured 3 % slow over 13 s, so it must never
      pace a real viewing. Turned on, it lets the drift inspector be exercised
      on a machine without a sound card. }
    property Force_Device_Clock: Boolean read FForce_Device_Clock write FForce_Device_Clock;
    function Audio_Lead_Seconds: Double;
    function Master_Seconds: Double;
    function Try_Start_Audio(Now_: Double): Boolean;
  end;

{ A URL with a network protocol is a live source: it never ends by itself and
  it can go quiet. Everything else (a plain path, file:) is treated as a file. }
function Is_Live_URL(const URL_: string): Boolean;

implementation

{ Network protocols that make a URL live. A drive letter or a plain path is a
  file even when it happens to contain a colon. }
function Is_Live_URL(const URL_: string): Boolean;
const
  C_Protocols: array [0 .. 11] of string =
    ('udp://', 'udplite://', 'rtp://', 'rtsp://', 'rtmp://', 'rtmps://',
    'http://', 'https://', 'tcp://', 'srt://', 'rtmpt://', 'rtmpe://');
var
  i: Integer;
  s: string;
begin
  Result := False;
  s := LowerCase(Trim(URL_));
  for i := Low(C_Protocols) to High(C_Protocols) do
    if s.StartsWith(C_Protocols[i]) then
        exit(True);
end;

{ Same converter setup as Player2 uses internally: 44.1 kHz stereo float out,
  the stream's own layout and format in. Kept here because Player2 keeps its
  copy in its implementation section. }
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
  av_channel_layout_default(@out_layout, C3_Out_Channels);
  if CodecContext^.ch_layout.nb_channels > 0 then
      av_channel_layout_copy(@in_layout, @CodecContext^.ch_layout)
  else
      av_channel_layout_default(@in_layout, 2);

  Result := swr_alloc();
  if Result <> nil then
    begin
      r := swr_alloc_set_opts2(@Result,
        @out_layout, AV_SAMPLE_FMT_FLT, C3_Out_Rate,
        @in_layout, CodecContext^.sample_fmt, CodecContext^.sample_rate,
        0, nil);
      if r < 0 then
        begin
          DoStatus('swr_alloc_set_opts2 failed: %s', [av_err2str(r)]);
          swr_free(@Result);
          Result := nil;
        end
      else
        begin
          r := swr_init(Result);
          if r < 0 then
            begin
              DoStatus('swr_init failed: %s', [av_err2str(r)]);
              swr_free(@Result);
              Result := nil;
            end;
        end;
    end;
  av_channel_layout_uninit(@in_layout);
  av_channel_layout_uninit(@out_layout);
end;

{ ------------------------------ TMem64_Order ------------------------------ }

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
  Key_Seen := False;
  Key_Skips := 0;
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
  Key_Seen := False;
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
procedure TRaster_Frag_Order.DoFree(var Data: TRaster_Frag);
begin
  DisposeObjectAndNil(Data.VideoData);
end;

procedure TAudio_Frag_Order.DoFree(var Data: TAudio_Frag);
begin
  DisposeObjectAndNil(Data.AudioData);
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
  FAbort_Flag := 0;
  FRead_Timeout_Ms := 0;
  FLast_Read_Result := 0;
  FLive := Is_Live_URL(URL_);
  if FLive then
      FRead_Timeout_Ms := C3_Live_Read_Timeout_Ms;
  { libav probes a stream by decoding a few frames and writes what it thinks
    about them to stderr. Joining a live source mid-GOP produces a page of
    "non-existing PPS" that describes the probe, not the playback: the packets
    the player feeds are gated on a key frame and decode cleanly. A player must
    not copy a dependency's internal chatter onto the application's console, so
    the log is muted here; everything worth knowing is reported through DoStatus.
    }
  if FFMPEGOK then
    begin
      av_log_set_level(0); // AV_LOG_PANIC
    end;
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

{ Called from libav's network loop, on the thread that is blocked in a read.
  Returning non-zero aborts whatever libav is waiting on, including the open
  handshake. Only the flag is touched, so this is safe from any thread. }
function Player3_Interrupt_CB(opaque: Pointer): Integer; cdecl;
begin
  Result := 0;
  if (opaque <> nil) and (PInteger(opaque)^ <> 0) then
      Result := 1;
end;

procedure TFFMPEG_Player_Extract_Tool.Abort_Read;
begin
  { An aligned 32 bit store is atomic on every target this unit builds for, and
    the reader either sees 0 or 1 - there is no read-modify-write to race with. }
  FAbort_Flag := 1;
end;

procedure TFFMPEG_Player_Extract_Tool.Clear_Abort;
begin
  FAbort_Flag := 0;
end;

{ Moves the container to a new position.

  Two things have to be reset together, and forgetting either one is what makes
  a naive seek look broken:

    * the container position - asked in the time base of the video stream when
      there is one, because that is the stream the demuxer lands on, and with
      AVSEEK_FLAG_BACKWARD so the landing point is a key frame the decoder can
      actually start from;
    * the decoder state - buffers flushed, the "waiting for a key packet" state
      re-armed, and the counters reset, so the frames still held by the old
      position cannot come out after the jump.

  This does not touch the caller's clock or queues: Sync.Seek_To does that. }
function TFFMPEG_Player_Extract_Tool.Seek_To(Seconds_: Double): Boolean;
var
  ts, r: Int64;
  tb: Double;
begin
  Result := False;
  if (FFormatCtx = nil) or (not Ready) then
      exit;
  if FLive then
    begin
      { A live source has no timeline to move to: its base belongs to the
        server, and the packets behind the live edge are already gone. }
      DoStatus('seek is not available on a live source');
      exit;
    end;

  if Seconds_ < 0 then
      Seconds_ := 0;
  if (VideoTotal > 0) and (Seconds_ > VideoTotal) then
      Seconds_ := VideoTotal;

  if (Current_Video <> nil) and (Current_Video^.Stream <> nil) then
      tb := Current_Video^.TB
  else
      tb := 0;

  if tb > 0 then
    begin
      ts := Round(Seconds_ / tb);
      r := av_seek_frame(FFormatCtx, Current_Video^.StreamIndex, ts, AVSEEK_FLAG_BACKWARD);
    end
  else
    begin
      ts := Round(Seconds_ * AV_TIME_BASE);
      r := av_seek_frame(FFormatCtx, -1, ts, AVSEEK_FLAG_BACKWARD);
    end;

  if r < 0 then
    begin
      DoStatus('seek to %.3f s failed: %s', [Seconds_, av_err2str(r)]);
      exit;
    end;

  Flush_Decoders;
  { A packet read before the seek took effect belongs to the old position. }
  if FPacket <> nil then
      av_packet_unref(FPacket);

  { Counters describe the position the player is at; after a jump they must
    describe the new one, otherwise every "frames decoded" readout is noise. }
  Current_VideoStream_Time := Seconds_;
  Current_AudioStream_Time := Seconds_;
  Current_Video_Frame := 0;
  Current_Audio_Frame := 0;
  Current_Video_Packet_Num := 0;
  Current_Audio_Packet_Num := 0;
  if (Current_Video <> nil) and (CurrentVideoStream_PerSecond_Frame() > 0) then
      Current_Video_Frame := Round(Seconds_ * CurrentVideoStream_PerSecond_Frame());
  if (Current_Audio <> nil) and (CurrentAudioStream_PerSecond_Frame() > 0) then
      Current_Audio_Frame := Round(Seconds_ * CurrentAudioStream_PerSecond_Frame());

  DoStatus('seek: container moved to %.3f s', [Seconds_]);
  Result := True;
end;

function TFFMPEG_Player_Extract_Tool.Reopen: Boolean;
var
  old_URL: TPascalString;
begin
  old_URL := FURL;
  { A pending abort belongs to the previous session: clear it before the new
    socket is opened, otherwise every read returns at once. }
  Clear_Abort;
  Result := OpenURL(old_URL, True);
  { A reopened stream arrives mid-GOP as well: the caller only learns the size
    and the frame rate from a stream whose decoder really opened. }
  if Result then
      DoStatus('reopened %s: %dx%d', [old_URL.Text, Width, Height]);
end;

{ Opens a URL and, for a live source, keeps trying until the picture can
  actually start.

  Joining a live stream lands anywhere inside a GOP. When that happens the
  video stream is announced by the program map but carries no SPS/PPS yet, its
  decoder cannot open, and the player would keep decoding sound with a frozen
  picture for the whole session. Waiting a moment and opening again lands on
  the next IDR, which is what every player does when it joins a live feed.

  A file is opened once: there is nothing to wait for. }
function TFFMPEG_Player_Extract_Tool.OpenURL(URL_: TPascalString; RTSP_Used_TCP_: Boolean): Boolean;
const
  C_Max_Attempts = 4;
  C_Retry_Pause_Ms = 400;
var
  attempt: Integer;
  has_picture: Boolean;
  tick_: TTimeTick;
begin
  attempt := 0;
  repeat
    inc(attempt);
    tick_ := GetTimeTick;
    Result := Try_Open_URL(URL_, RTSP_Used_TCP_);
    if not Result then
      begin
        { A network source that refuses the first handshake is often simply
          not producing yet. }
        if (not FLive) or (attempt >= C_Max_Attempts) then
            exit;
        TCompute.Sleep(C_Retry_Pause_Ms);
        continue;
      end;

    { A video decoder opened without SPS/PPS reports zero geometry and would
      never produce a frame. That is not a usable picture even though the
      stream exists, so it is treated like a failed attempt. }
    has_picture := (Current_Video <> nil) and (Current_Video^.CodecContext <> nil) and
      (Current_Video^.CodecContext^.width > 0) and (Current_Video^.CodecContext^.height > 0);

    { The outcome of every attempt is worth a line: without it a caller that
      waits for a keyframe looks like a caller that hangs. Both the decoder and
      its context may be absent at this point, so neither is assumed. }
    if (Current_Video <> nil) and (Current_Video^.CodecContext <> nil) then
        DoStatus('open attempt %d/%d in %d ms: video %dx%d, picture=%s',
          [attempt, C_Max_Attempts, GetTimeTick - tick_,
          Current_Video^.CodecContext^.width, Current_Video^.CodecContext^.height,
          BoolToStr(has_picture, True)])
    else
        DoStatus('open attempt %d/%d in %d ms: no video decoder, container video streams=%d',
          [attempt, C_Max_Attempts, GetTimeTick - tick_, FContainer_Video_Streams]);

    if (not FLive) or has_picture or (FContainer_Video_Streams <= 0) then
        exit;
    if attempt >= C_Max_Attempts then
      begin
        DoStatus('live source announces video but no picture could start after %d attempts', [attempt]);
        exit;
      end;
    DoStatus('live join found no usable keyframe yet, reopening (attempt %d)', [attempt + 1]);
    Close;
    TCompute.Sleep(C_Retry_Pause_Ms);
  until False;
end;

function TFFMPEG_Player_Extract_Tool.Try_Open_URL(URL_: TPascalString; RTSP_Used_TCP_: Boolean): Boolean;
var
  AV_Options: PPAVDictionary;
  R: integer;
  i: integer;
  { FFmpeg on Windows reads a char* path as UTF-8 and converts it to a wide
    string with MultiByteToWideChar(CP_UTF8, ...). TPascalString.BuildAnsiChar
    produces the system code page instead (GBK on a Chinese Windows), so the
    bytes of any non ASCII path are not valid UTF-8, the conversion fails, and
    the file protocol reports EINVAL - the caller only sees
    "could not open URL ...: Invalid argument". Every film inside a folder with
    a Chinese name was therefore unopenable while the same file copied next to
    the exe played fine. p_buff keeps the UTF-8 bytes alive for the whole open
    and is a managed local, so nothing has to be freed by hand. }
  p_buff: UTF8String;
  p: PAnsiChar;
  st_: PAVStream;

  procedure Opt(const Key_, Value_: string);
  var
    k, v: UTF8String;
  begin
    { Option keys are ASCII today, but the same rule applies to anything libav
      compares as text, so both halves go out as UTF-8. }
    k := UTF8String(Key_);
    v := UTF8String(Value_);
    av_dict_set(@AV_Options, PAnsiChar(k), PAnsiChar(v), 0);
  end;

begin
  Result := False;
  Close;
  FURL := URL_;
  FLive := Is_Live_URL(URL_);
  if FLive and (FRead_Timeout_Ms <= 0) then
      FRead_Timeout_Ms := C3_Live_Read_Timeout_Ms;
  { Whatever made the previous session fail must not poison this one. }
  Clear_Abort;
  FLast_Read_Result := 0;

  AV_Options := nil;
  p_buff := UTF8String(URL_.Text);
  p := PAnsiChar(p_buff);
  try
      try
          { Eight megabytes of socket buffer is right for a file over http and
            wrong for a live feed: at 2.5 Mbit/s it holds twenty seconds, so a
            reconnect would replay twenty seconds of the previous stream before
            the new one appears. Half a megabyte is under two seconds. }
          if FLive then
              Opt('buffer_size', umlIntToStr(512 * 1024))
          else
              Opt('buffer_size', umlIntToStr(8 * 1024 * 1024));
          Opt('stimeout', '6000000');
          Opt('max_delay', '50000000');
          Opt('thread_queue_size', '1024');
          if FLive then
            begin
              { A quiet socket must fail instead of blocking the decode thread:
                this is the only way the caller learns that the stream died. }
              Opt('rw_timeout', umlIntToStr(FRead_Timeout_Ms * 1000));
              Opt('timeout', umlIntToStr(FRead_Timeout_Ms * 1000));
              { UDP mpegts loses packets on a loaded machine; a non fatal
                overrun keeps the picture running instead of killing the open. }
              Opt('overrun_nonfatal', '1');
              { A live source never has a duration to find, but the probe has
                to reach an IDR: H.264 carries SPS/PPS in band with the key
                frame, so a window shorter than one GOP opens a stream whose
                decoder has no parameters and produces no picture at all. Three
                seconds covers the 1-2 s GOP of a normal live encoder, and
                find_stream_info returns earlier whenever it already has the
                parameters. }
              Opt('probesize', '3000000');
              Opt('analyzeduration', '3000000');
            end;
          if RTSP_Used_TCP_ then
            begin
              Opt('rtsp_flags', '+prefer_tcp');
              Opt('rtsp_transport', '+tcp');
            end
          else
            begin
              Opt('rtsp_transport', 'udp');
              Opt('min_port', '8000');
              Opt('max_port', '20000');
            end;

          { The context is allocated here, not by avformat_open_input, because
            the interrupt callback has to be installed before the open starts:
            an open on a dead TCP endpoint blocks in connect() otherwise. }
          FFormatCtx := avformat_alloc_context();
          if FFormatCtx = nil then
            begin
              DoStatus('avformat_alloc_context failed');
              exit;
            end;
          FFormatCtx^.interrupt_callback.callback := @Player3_Interrupt_CB;
          FFormatCtx^.interrupt_callback.opaque := @FAbort_Flag;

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
              av_dump_format(FFormatCtx, 0, p, 0);

          { How many video streams the container declares, whether or not a
            decoder could be opened for them. OpenURL tells "an audio only
            source" from "the picture has not started yet" with this count. }
          FContainer_Video_Streams := 0;
          for i := 0 to FFormatCtx^.nb_streams - 1 do
            begin
              st_ := av_stream_get(FFormatCtx, i);
              if (st_ <> nil) and (st_^.codecpar <> nil) and
                (st_^.codecpar^.codec_type = AVMEDIA_TYPE_VIDEO) then
                  inc(FContainer_Video_Streams);
            end;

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
      { p_buff is a managed local: the compiler releases it on the way out. }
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
    else
      begin
        { A decoder that cannot open the middle of a GOP fails on every packet
          of that GOP. Reporting each one turns the log into noise, so only the
          first few are reported. }
        inc(FCodec_Error_Log_Num);
        if FCodec_Error_Log_Num <= 5 then
            DoStatus('receive_frame failed on stream %d: %s', [Codec_Stream_^.StreamIndex, av_err2str(r)]);
      end;
  end;
end;

function TFFMPEG_Player_Extract_Tool.ReadFrameInternal(Fire_Event: Boolean): TDecode_State;
var
  i: integer;
  p: PCodec_Stream_;
  r: integer;
  pkt_sec: Double;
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
      FLast_Read_Result := r;
      if r < 0 then
        begin
          if r = AVERROR_EXIT then
            begin
              { Abort_Read was called: the session is being torn down. This is
                an orderly stop, so nothing is drained and nothing is reported. }
              FDraining := True;
              exit(dsError);
            end;
          if FLive and (r <> AVERROR_EOF) then
            begin
              { A socket that times out or resets is not the end of a live
                stream. Draining the decoders would leave them finished, so the
                caller gets dsError and is expected to reopen the source. }
              DoStatus('live read failed: %s', [av_err2str(r)]);
              exit(dsError);
            end;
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

      { A live source is joined wherever the previous segment stopped, often in
        the middle of a GOP. An h264 decoder fed slices without their parameter
        set prints "non-existing PPS 0 referenced" and throws away everything
        until the next IDR, which costs seconds of picture and floods the log.
        Waiting for the first key packet costs at most one GOP and starts on a
        frame the decoder can actually use. }
      if p^.IsVideo and FLive and (not p^.Key_Seen) then
        if (FPacket^.flags and AV_PKT_FLAG_KEY) <> 0 then
            p^.Key_Seen := True
        else
          begin
            { A source whose packets never carry the key flag would otherwise
              be skipped forever: after a few hundred tries the decoder is
              given the stream as it is. }
            inc(p^.Key_Skips);
            if p^.Key_Skips > 500 then
                p^.Key_Seen := True
            else
              begin
                av_packet_unref(FPacket);
                continue;
              end;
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
        begin
          inc(FCodec_Error_Log_Num);
          if FCodec_Error_Log_Num <= 5 then
              DoStatus('send_packet failed on stream %d: %s', [p^.StreamIndex, av_err2str(r)]);
        end;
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

procedure TFFMPEG_Player_Extract_Tool.Flush_Decoders;
var
  i: integer;
  p: PCodec_Stream_;
begin
  for i := 0 to FCodec_Stream_Pool.Count - 1 do
    begin
      p := FCodec_Stream_Pool[i];
      if not Is_Selected_Stream(p) then
          continue;
      if p^.CodecContext <> nil then
          avcodec_flush_buffers(p^.CodecContext);
      { A flushed decoder continues from the next keyframe, so it is not
        draining, has not seen the end of anything, and must wait for a key
        packet again: the next packet after a break may start mid-GOP. }
      p^.Drained := False;
      p^.Sent_EOF := False;
      p^.Key_Seen := False;
      p^.Key_Skips := 0;
    end;
  FDraining := False;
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
  FContainer_Video_Streams := 0;
  FCodec_Error_Log_Num := 0;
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
procedure TMem64_Order.DoFree(var Data: TMem64);
begin
  DisposeObjectAndNil(Data);
end;

{ -------------------------- TFFMPEG_MiniAudio_Device ----------------------- }

constructor TFFMPEG_MiniAudio_Device.Create(Player_: TFFMPEG_Player_Extract_Tool);
var
  i: Integer;
  p: PCodec_Stream_;
begin
  inherited Create;
  FPlayer := Player_;
  Backend_Override := ma_backend_count;
  FReady := False;
  FSound_Ready := False;
  FPrepared := False;
  FPlaying := False;
  FBackend := '';
  FContext := nil;
  FDevice := nil;
  FQueue := TMem64_Order.Create;
  FLock := TCritical.Create(ClassName + '.Lock');
  FCurFrag := nil;
  FCurPos := 0;
  FBuff := TMem64.Create;
  FBuff.Size := C3_Out_Rate * C3_Frame_Bytes;
  FFrames := 0;
  FMediaFrames := 0;
  FSilentFrames := 0;
  FUnderruns := 0;
  FLastStarved := False;

  { One converter per audio stream, the same way Player2 prepares them: the
    sync tool will feed whichever stream the caller selected. Streams is the
    read-only view of the pool; the pool itself is private to Player2. }
  if (FPlayer <> nil) and FPlayer.Enabled_Audio then
    for i := 0 to FPlayer.Streams.Count - 1 do
      begin
        p := FPlayer.Streams[i];
        if not p^.IsAudio then
            continue;
        if p^.SWR_CTX = nil then
            p^.SWR_CTX := CreateSWR(p^.CodecContext);
        if p^.SWR_CTX <> nil then
            FReady := True;
      end;
end;

destructor TFFMPEG_MiniAudio_Device.Destroy;
begin
  Stop;
  if FDevice <> nil then
    begin
      ma_device_uninit(FDevice);
      FDevice := nil;
    end;
  if FContext <> nil then
    begin
      ma_context_uninit(FContext);
      FContext := nil;
    end;
  DisposeObjectAndNil(FCurFrag);
  DisposeObjectAndNil(FBuff);
  DisposeObjectAndNil(FQueue);
  DisposeObjectAndNil(FLock);
  inherited Destroy;
end;

procedure TFFMPEG_MiniAudio_Device.Lock;
begin
  FLock.Lock;
end;

procedure TFFMPEG_MiniAudio_Device.UnLock;
begin
  FLock.UnLock;
end;

{ Device worker thread. Must not allocate and must not wait: whatever is not
  available right now is silence, which keeps the clock honest. }
procedure TFFMPEG_MiniAudio_Device.Data_Callback(aUserData: Pointer; aOutput, aInput: Pointer; aFrameCount: ma_uint32);
var
  outBytes, filled: Int64;
  dst: PByte;
  n: Int64;
  starved: Boolean;
begin
  if aOutput = nil then
      exit;
  outBytes := Int64(aFrameCount) * C3_Frame_Bytes;
  starved := False;
  Lock;
  try
      dst := aOutput;
      filled := 0;
      while filled < outBytes do
        begin
          if (FCurFrag = nil) or (FCurPos >= FCurFrag.Size) then
            begin
              if not Take_Next_Fragment then
                  break;
            end;
          n := FCurFrag.Size - FCurPos;
          if n > outBytes - filled then
              n := outBytes - filled;
          Move(PByte(FCurFrag.Memory)[FCurPos], dst^, n);
          inc(FCurPos, n);
          inc(filled, n);
          inc(dst, n);
        end;
      if filled < outBytes then
        begin
          FillChar(dst^, outBytes - filled, 0);
          inc(FSilentFrames, (outBytes - filled) div C3_Frame_Bytes);
          inc(FUnderruns);
          starved := True;
        end;
      inc(FFrames, aFrameCount);
      { Only bytes that carried sound move the media clock. Silence keeps the
        device alive but is not media: counting it would let the clock run past
        a stalled source and mark every frame that arrives afterwards as late. }
      inc(FMediaFrames, filled div C3_Frame_Bytes);
      FLastStarved := starved;
  finally
      UnLock;
  end;
end;

{ Called with the lock held. Drops the finished fragment and takes the next. }
function TFFMPEG_MiniAudio_Device.Take_Next_Fragment: Boolean;
begin
  DisposeObjectAndNil(FCurFrag);
  FCurPos := 0;
  if FQueue.Num <= 0 then
      exit(False);
  FCurFrag := FQueue.Current^.Data;
  FQueue.Current^.Data := nil;
  FQueue.Next;
  Result := (FCurFrag <> nil) and (FCurFrag.Size > 0);
end;

function TFFMPEG_MiniAudio_Device.Prepare: Boolean;
var
  CtxCfg: ma_context_config;
  DevCfg: ma_device_config;
  res: ma_result;
  tick_: TTimeTick;
  devs, caps: ma_device_info_array;
begin
  if FPrepared then
      exit(FSound_Ready);
  FPrepared := True;
  if not FReady then
      exit(False);

  tick_ := GetTimeTick;
  CtxCfg := ma_context_config_init;
  CtxCfg.LogLevel := ma_log_level_error;
  CtxCfg.Backend := Backend_Override;
  FContext := TmaContext.Create(CtxCfg);
  if FContext = nil then
    begin
      DoStatus('MiniAudio: context creation failed');
      exit(False);
    end;
  { A machine with no playback endpoint makes the backends spend seconds each
    before giving up, so the cost of every step of the open is reported: it is
    the difference between "the stream is slow" and "the sound card is absent". }
  DoStatus('MiniAudio: context ready in %d ms (backend %s)', [GetTimeTick - tick_, FContext.BackendName]);

  { A machine can announce a working backend while owning no playback endpoint
    at all (a virtual machine, a server, a session without audio redirection).
    ma_device_init does not come back in that case - it neither opens nor fails,
    the caller simply never returns - so the endpoint list is asked first. The
    enumeration is free (0 ms measured) while the init is unbounded. }
  if Backend_Override <> ma_backend_null then
    begin
      res := FContext.GetDevices(devs, caps);
      DoStatus('MiniAudio: %d playback endpoint(s) reported (result=%d)', [Length(devs), Ord(res)]);
      if (res = MA_SUCCESS) and (Length(devs) = 0) then
        begin
          { No endpoint at all. Rebuild the context on the Null backend instead
            of giving up: the device then consumes frames in real time without
            making a sound, so Media_Seconds still measures where the sound
            track has reached. That is what keeps A/V sync testable - and the
            clock stable - on a machine that owns no sound card. Sound_Ready
            stays False, so nobody mistakes this for real audio output. }
          DoStatus('MiniAudio: no playback endpoint, switching to the Null clock backend');
          DisposeObjectAndNil(FContext);
          CtxCfg.Backend := ma_backend_null;
          FContext := TmaContext.Create(CtxCfg);
          if FContext = nil then
            begin
              DoStatus('MiniAudio: Null backend context creation failed');
              exit(False);
            end;
          FNull_Clock := True;
          DoStatus('MiniAudio: Null clock context ready (backend %s)', [FContext.BackendName]);
        end;
    end
  else
      FNull_Clock := True;

  DevCfg := ma_device_config_init(ma_device_type_playback);
  DevCfg.SampleRate := C3_Out_Rate;
  DevCfg.PeriodSizeInMilliseconds := 20;
  DevCfg.Periods := 4;
  DevCfg.Playback.Format := ma_format_f32;
  DevCfg.Playback.Channels := C3_Out_Channels;
  DevCfg.Playback.ShareMode := ma_share_mode_shared;
  DevCfg.DataCallback := Data_Callback;
  DevCfg.UserData := nil;

  tick_ := GetTimeTick;
  res := ma_device_init(FContext, DevCfg, FDevice);
  DoStatus('MiniAudio: device init %d in %d ms', [Ord(res), GetTimeTick - tick_]);
  if res <> MA_SUCCESS then
    begin
      DoStatus('MiniAudio: device init failed (%d)', [Ord(res)]);
      FDevice := nil;
      exit(False);
    end;

  FBackend := FDevice.BackendName;
  { The port falls back to the Null backend when no endpoint can be opened.
    That is useful for tests, but it is not sound: reporting it as a working
    card would hand the clock to a device that consumes nothing. }
  FSound_Ready := not SameText(FBackend, 'Null');
  if not FSound_Ready then
      DoStatus('MiniAudio: no playback device, the Null clock drives the media time');
  { The caller cares whether a device can run, not whether it makes noise. }
  Result := FDevice <> nil;
end;

function TFFMPEG_MiniAudio_Device.Play(restart_: Boolean): Boolean;
begin
  Result := False;
  { Prepare is idempotent and reports whether a device exists; the Null clock
    device counts as one, although it makes no sound. }
  if not FPrepared then
      Prepare;
  if FDevice = nil then
      exit;
  if FPlaying then
      exit(True);
  if restart_ then
    begin
      Lock;
      try
          { A restart throws the played counter away, and the clock is built on
            it, so whoever calls this must also re-base the clock. Say so. }
          if (FFrames > 0) or (FMediaFrames > 0) then
              DoStatus('device play(restart): played counter %.3f s dropped',
                [FFrames / C3_Out_Rate]);
          FFrames := 0;
          FMediaFrames := 0;
          FSilentFrames := 0;
          FUnderruns := 0;
          FLastStarved := False;
      finally
          UnLock;
      end;
    end;
  if FDevice.Start = MA_SUCCESS then
    begin
      FPlaying := True;
      Result := True;
    end;
end;

procedure TFFMPEG_MiniAudio_Device.Stop;
begin
  if FDevice <> nil then
      FDevice.Stop;
  FPlaying := False;
  Lock;
  try
      DisposeObjectAndNil(FCurFrag);
      FCurPos := 0;
      FQueue.Clear;
      FLastStarved := False;
  finally
      UnLock;
  end;
end;

procedure TFFMPEG_MiniAudio_Device.Suspend;
begin
  { ma_device_stop waits for the callback to return, so after this line no one
    is inside Data_Callback and the queue can be touched by the reader thread.
    Unlike Stop, nothing is thrown away: the fragment being played and the
    offset inside it survive. }
  if FDevice <> nil then
      FDevice.Stop;
  FPlaying := False;
end;

function TFFMPEG_MiniAudio_Device.Resume_Play: Boolean;
begin
  Result := False;
  if FDevice = nil then
      exit;
  if FPlaying then
      exit(True);
  if FDevice.Start = MA_SUCCESS then
    begin
      FPlaying := True;
      Result := True;
    end;
end;

function TFFMPEG_MiniAudio_Device.isStop: Boolean;
begin
  Result := not FPlaying;
end;

function TFFMPEG_MiniAudio_Device.isPrepare: Boolean;
begin
  Result := FPrepared and (FSound_Ready or FNull_Clock);
end;

function TFFMPEG_MiniAudio_Device.isPlaying: Boolean;
begin
  Result := FPlaying and (FSound_Ready or FNull_Clock);
end;

function TFFMPEG_MiniAudio_Device.isWaiting: Boolean;
begin
  Result := FPlaying and (FSound_Ready or FNull_Clock) and FLastStarved;
end;

procedure TFFMPEG_MiniAudio_Device.Set_Backend(aBackend: ma_backend);
begin
  if FPrepared then
    begin
      DoStatus('MiniAudio: backend cannot change after the device was prepared');
      exit;
    end;
  Backend_Override := aBackend;
end;

function TFFMPEG_MiniAudio_Device.Output_Capacity_Samples: Integer;begin
  Result := FBuff.Size div C3_Frame_Bytes;
  if Result < 1 then
      Result := 1;
end;

function TFFMPEG_MiniAudio_Device.Convert_To_Buffer(Input: PCodec_Stream_): Integer;
var
  cap, got, need: Integer;
  p: PByte;
begin
  Result := 0;
  if (not FReady) or (Input = nil) or (Input^.Frame = nil) then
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
      FBuff.Size := need * C3_Frame_Bytes;
      cap := Output_Capacity_Samples;
    end;

  p := FBuff.Memory;
  got := swr_convert(Input^.SWR_CTX, @p, cap, av_frame_data_ptr(Input^.Frame), Input^.Frame^.nb_samples);
  if got < 0 then
    begin
      DoStatus('swr_convert failed: %s', [av_err2str(got)]);
      exit;
    end;
  Result := got * C3_Frame_Bytes;
end;

procedure TFFMPEG_MiniAudio_Device.TransformTo(Input: PCodec_Stream_; Output_: TMem64);
var
  siz: Integer;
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

function TFFMPEG_MiniAudio_Device.FlushFrame(Input: PCodec_Stream_): Integer;
begin
  Result := Convert_To_Buffer(Input);
  if Result > 0 then
      Flush(FBuff.Memory, Result);
end;

procedure TFFMPEG_MiniAudio_Device.Flush(p: PByte; siz: Integer);
var
  Mem_: TMem64;
begin
  if (p = nil) or (siz <= 0) then
      exit;
  Mem_ := TMem64.Create;
  Mem_.WritePtr(p, siz);
  Mem_.Position := 0;
  Lock;
  try
      { While the card is not running this queue is the only place the sound
        lives; bound it so a machine that can never open a device does not
        collect the whole file. }
      while FQueue.Num >= C3_Max_Queued_Audio do
          FQueue.Next;
      FQueue.Push(Mem_);
  finally
      UnLock;
  end;
end;

procedure TFFMPEG_MiniAudio_Device.Flush(Mem_: TMem64);
var
  tmp: TMem64;
begin
  if (Mem_ = nil) or (Mem_.Size <= 0) then
      exit;
  tmp := TMem64.Create;
  tmp.SwapInstance(Mem_);
  Lock;
  try
      while FQueue.Num >= C3_Max_Queued_Audio do
          FQueue.Next;
      FQueue.Push(tmp);
  finally
      UnLock;
  end;
end;

procedure TFFMPEG_MiniAudio_Device.Clear;
begin
  Lock;
  try
      DisposeObjectAndNil(FCurFrag);
      FCurPos := 0;
      FQueue.Clear;
  finally
      UnLock;
  end;
end;

function TFFMPEG_MiniAudio_Device.Played_Seconds: Double;
begin
  Result := FFrames / C3_Out_Rate;
end;

function TFFMPEG_MiniAudio_Device.Media_Seconds: Double;
begin
  Result := FMediaFrames / C3_Out_Rate;
end;

{ ------------------------- TFFMPEG_Player_Sync_Tool3 ----------------------- }
constructor TFFMPEG_Player_Sync_Tool3.Create(Player_: TFFMPEG_Player_Extract_Tool; Width_, Height_: TGeoFloat);
begin
  inherited Create;
  Player := Player_;
  FVideo_Codec_Stream := Player.Current_Video;
  FAudio_Codec_Stream := Player.Current_Audio;
  FAudioDelay := 0;
  FSyncAccuracy := 0.1;
  FClock_Rate := 1.0;
  FDrift_Tick := 0;
  FDrift_Fix_Num := 0;
  FDrift_Last := 0;
  FDrift_Worst := 0;
  FLead_Valid := False;
  FLead_Ref := 0;
  FLead_Warned := False;
  FForce_Device_Clock := False;
  Raster_Frag_Order := TRaster_Frag_Order.Create;
  Audio_Frag_Order := TAudio_Frag_Order.Create;
  FVideoTrans := TFFMPEG_Player_Video_Transform.Create(Player, Width_, Height_);
  FAudioTrans := TFFMPEG_MiniAudio_Device.Create(Player);
  FRealTimeMode := False;
  { A network source is live unless the caller says otherwise. }
  FLive_Mode := (Player <> nil) and Player.Live;
  FSerialized_Tool := nil;
  FAuto_Write_Serialized := False;
  Last_Process_Is_Video := False;
  Last_Process_Is_Audio := False;
  Process_Video_Num := 0;
  Process_Audio_Num := 0;
  FDropped_Video := 0;
  FDropped_Audio := 0;
  FBreaks := 0;
  FShown_PTS := 0;
  FShown_Master := 0;
  FOut_Width := Width_;
  FOut_Height := Height_;
  FBackend_Override := ma_backend_count;
  if FLive_Mode then
      FMax_Audio_Lead := C3_Live_Max_Lead
  else
      FMax_Audio_Lead := C3_Max_Audio_Lead;
  Reset_Clock;
  { The device stays lazy: the caller may still pick a backend, and a source
    without sound must not open a card at all. }
end;

destructor TFFMPEG_Player_Sync_Tool3.Destroy;
begin
  DisposeObjectAndNil(FAudioTrans);
  DisposeObjectAndNil(FVideoTrans);
  DisposeObjectAndNil(Audio_Frag_Order);
  DisposeObjectAndNil(Raster_Frag_Order);
  inherited Destroy;
end;

procedure TFFMPEG_Player_Sync_Tool3.SetRealTimeMode(const Value: Boolean);
begin
  if FRealTimeMode = Value then
      exit;
  FRealTimeMode := Value;
  FAudioTrans.Stop;
  Raster_Frag_Order.Clear;
  Audio_Frag_Order.Clear;
  Reset_Clock;
end;

procedure TFFMPEG_Player_Sync_Tool3.Set_Live_Mode(const Value: Boolean);
begin
  if FLive_Mode = Value then
      exit;
  FLive_Mode := Value;
  if FLive_Mode then
      FMax_Audio_Lead := C3_Live_Max_Lead
  else
      FMax_Audio_Lead := C3_Max_Audio_Lead;
  FAudioTrans.Stop;
  Raster_Frag_Order.Clear;
  Audio_Frag_Order.Clear;
  Reset_Clock;
end;

procedure TFFMPEG_Player_Sync_Tool3.Set_Serialized_Tool(const Value: TRasterSerialized);
begin
  FSerialized_Tool := Value;
end;

procedure TFFMPEG_Player_Sync_Tool3.Set_Auto_Write_Serialized(const Value: Boolean);
begin
  FAuto_Write_Serialized := Value;
end;

{ Forgets the timeline but keeps the decoded queues: the caller uses this when
  it wants a fresh clock on the same data (a seek that was already performed,
  a mode change). A source that was reopened wants Restart instead, because the
  old fragments no longer belong to the new stream. }
procedure TFFMPEG_Player_Sync_Tool3.Reset_Clock;
begin
  { A fresh session cannot be in a break storm: the flag belongs to the socket
    that produced it. }
  FBreak_Storm := False;
  FLast_Break_Tick := GetTimeTick;
  FLock_Lost_Tick := 0;
  FAnchored := False;
  FBase_PTS := 0;
  FAnchor_Tick := 0;
  FClock_Media := 0;
  FClock_Tick := 0;
  FAudio_Base_PTS := 0;
  FClock_Base_PTS := 0;
  FAudio_Clock := False;
  FAlign_Ready := False;
  FAudio_Last_Pos := 0;
  FAudio_Stall_Tick := 0;
  { A starve is a property of one continuous play run. Clearing it here keeps
    the after-starve content correction from firing on a later, healthy run. }
  FAudio_Starve_Num := 0;
  FAudio_Retry_Tick := 0;
  FAudio_Fail_Logged := False;
  FAudio_Fed_PTS := 0;
  { The starve watch belongs to one timeline. The release counter is a session
    statistic and survives a reset, so the log keeps a running total. }
  FAudio_Media_Pos := 0;
  FAudio_Media_Tick := 0;
  FAudio_Starve_Wall := False;
  FVideo_Seen := False;
  FAudio_Seen := False;
  FVideo_In_PTS := 0;
  FAudio_In_PTS := 0;
  FLast_Media_PTS := 0;
  FLast_Media_Tick := GetTimeTick;
  FCand_Valid := False;
  FCand_PTS := 0;
  FCand_Hits := 0;
  { A new timeline restarts the drift inspector: its period must not be spent
    comparing two different bases. }
  FClock_Rate := 1.0;
  FDrift_Tick := 0;
  FDrift_Last := 0;
  FLead_Valid := False;
  FLead_Ref := 0;
  FLead_Warned := False;
  FPaused := False;
  FSeek_Settle := False;
end;

{ Freeze the media clock. The caller stops reading while paused, so the frame
  on screen stays and playback continues at the exact media time it stopped. }
{ Freeze the media clock and let the device go quiet. The caller stops reading
  while paused, so the frame on screen stays and playback continues at the exact
  media time it stopped. A device left running would keep moving its play
  position through silence and every resume would start a few milliseconds off. }
procedure TFFMPEG_Player_Sync_Tool3.Pause;
begin
  FPaused := True;
  FAudioTrans.Suspend;
end;

procedure TFFMPEG_Player_Sync_Tool3.Resume;
begin
  { Rebase the wall tick so the pause does not become a jump: the clock picks
    up at the exact value it was frozen at. }
  FClock_Tick := GetTimeTick;
  FDrift_Tick := 0;
  FLock_Lost_Tick := 0;
  { The buffer depth changed while the clock stood still: take a new reference
    instead of comparing against a value from before the pause. }
  FLead_Valid := False;
  FLead_Ref := 0;
  { The pause froze the media counters on purpose, so the bookmarks that detect
    a card consuming nothing must start again here: otherwise the first round
    after the resume sees a counter that has "not moved" for the whole pause
    and reports a starve that never happened. }
  FAudio_Last_Pos := FAudioTrans.Played_Seconds;
  FAudio_Stall_Tick := 0;
  FAudio_Media_Pos := FAudioTrans.Media_Seconds;
  FAudio_Media_Tick := 0;
  FPaused := False;
  FAudioTrans.Resume_Play;
end;

{ Jumps to Seconds_ inside the file that is already open.

  Order matters. The device is stopped first, so no fragment of the old
  position is consumed after the container has moved; the queues are dropped,
  because they hold media the new clock will never reach; the container and the
  decoders are moved; and only then is the clock put on the requested time.

  The clock is set to the requested time and held there (FSeek_Settle) until a
  picture is presented. The demuxer lands on a key frame at or before the
  request, so a dozen pictures of older content come out of the decoder first;
  a running clock would drop them anyway at the drop margin, and a frozen one
  makes the landing exact. }
function TFFMPEG_Player_Sync_Tool3.Seek_To(Seconds_: Double): Boolean;
var
  was_paused: Boolean;
begin
  Result := False;
  if Player = nil then
      exit;
  if Player.Live then
    begin
      DoStatus('seek is not available on a live source');
      exit;
    end;

  was_paused := FPaused;

  FAudioTrans.Stop;
  FAudio_Clock := False;
  FAudio_Starve_Wall := False;
  FAlign_Ready := False;
  FAudio_Retry_Tick := 0;
  FAudio_Fail_Logged := False;
  FAudio_Stall_Tick := 0;
  FAudio_Media_Pos := 0;
  FAudio_Media_Tick := 0;
  Raster_Frag_Order.Clear;
  Audio_Frag_Order.Clear;

  if not Player.Seek_To(Seconds_) then
    begin
      { The container did not move. The queues are gone but the decoders are
        exactly where they were, so the session can continue from the current
        time instead of being left half reset. }
      Reset_Clock;
      if was_paused then
          Pause;
      exit;
    end;

  Reset_Clock;
  Anchor_At(Seconds_);
  { Only a picture can release the hold, so it is only taken when a video
    decoder really exists. A sound only file jumps straight to the new time. }
  FSeek_Settle := FVideoTrans.Ready and (FVideo_Codec_Stream <> nil);
  FSeek_Tick := GetTimeTick;
  FSeek_Audio_Frames := FAudioTrans.Frames_Played;
  FSeek_To := Seconds_;
  FLast_Media_PTS := Seconds_;
  { The diagnostics must not compare the picture of the position that was left
    with the clock of the new one: until the first frame lands, the reported
    picture time is the requested time, so the presentation error reads 0
    instead of a jump sized error that looks like a broken decoder. }
  FShown_PTS := Seconds_;
  FShown_Master := Seconds_;
  FLast_Media_Tick := GetTimeTick;
  DoStatus('seek: clock set to %.3f s, waiting for the first picture', [Seconds_]);
  if was_paused then
      Pause;
  Result := True;
end;

procedure TFFMPEG_Player_Sync_Tool3.Anchor_At(const PTS_: Double);
begin
  FBase_PTS := PTS_;
  FClock_Media := PTS_;
  FClock_Tick := GetTimeTick;
  FAnchor_Tick := FClock_Tick;
  FAnchored := True;
end;

{ A new timeline: stop the device, throw away everything that belongs to the
  old one and anchor at the first timestamp of the new one. This is what turns
  a reconnected live source from "19 s behind forever" into "one skipped
  moment". }
procedure TFFMPEG_Player_Sync_Tool3.Re_Anchor(const PTS_: Double; const Reason_: string);
var
  old_: Double;
begin
  old_ := FClock_Media;
  FAudioTrans.Stop;
  FAudio_Clock := False;
  FAudio_Starve_Wall := False;
  FAlign_Ready := False;
  FAudio_Retry_Tick := 0;
  FAudio_Fail_Logged := False;
  FAudio_Last_Pos := 0;
  FAudio_Stall_Tick := 0;
  FAudio_Media_Pos := 0;
  FAudio_Media_Tick := 0;
  Raster_Frag_Order.Clear;
  Audio_Frag_Order.Clear;
  { Frames already fed to the decoders still come out after this point and
    carry the old timeline: they would fill the queue with media the clock will
    never reach. }
  if Player <> nil then
      Player.Flush_Decoders;
  Anchor_At(PTS_);
  // The new timeline is now the reference: the next fragment must not look
  // like another jump against the timeline we just left.
  FAudio_In_PTS := PTS_;
  FVideo_In_PTS := PTS_;
  { The hole the wall clock must not cross starts here. }
  FLast_Media_PTS := PTS_;
  FLast_Media_Tick := GetTimeTick;
  { Two breaks in a row inside the storm window: the socket carries the tail of
    the old stream mixed with the new one, and re-anchoring would keep chasing
    them. Report it so the caller can reopen instead. }
  if GetTimeTick - FLast_Break_Tick < C3_Break_Storm_Window_Ms then
    begin
      FBreak_Storm := True;
      DoStatus('timeline broke twice within %d ms: the session needs a reopen',
        [GetTimeTick - FLast_Break_Tick]);
    end;
  FLast_Break_Tick := GetTimeTick;
  { A big step backwards on a live stream is a source restart, and the tail of
    the old stream keeps coming out of the demuxer interleaved with the new one
    (mpegts reorders by timestamp, so no packet level filter can separate them).
    Re-anchoring in place would chase the old packets for seconds; a reopen on a
    fresh socket is clean, so ask for it at once instead of waiting for the
    picture to drift away from the clock. }
  if FLive_Mode and (PTS_ < old_ - C3_Reopen_After_Jump) then
    begin
      FBreak_Storm := True;
      DoStatus('timeline stepped back %.3f s: the session needs a reopen',
        [old_ - PTS_]);
    end;
  FCand_Valid := False;
  inc(FBreaks);
  DoStatus('timeline re-anchored at %.3f s (%s), was %.3f s, break #%d',
    [PTS_, Reason_, old_, FBreaks]);
end;

{ Remembers a jumping timestamp and reports True once the same new timeline
  has been seen C3_Cand_Hits fragments in a row. Until then the fragment is
  held back, so a single stray datagram cannot move the clock. }
function TFFMPEG_Player_Sync_Tool3.Confirm_Jump(const PTS_: Double): Boolean;
begin
  if FCand_Valid and (Abs(PTS_ - FCand_PTS) <= C3_Cand_Window) then
      inc(FCand_Hits)
  else
    begin
      FCand_Valid := True;
      FCand_PTS := PTS_;
      FCand_Hits := 1;
    end;
  Result := FCand_Hits >= C3_Cand_Hits;
  if Result then
    begin
      FCand_Valid := False;
      FCand_Hits := 0;
    end;
end;

procedure TFFMPEG_Player_Sync_Tool3.Restart(const Reason_: string);begin
  FAudioTrans.Stop;
  FAudio_Clock := False;
  FAlign_Ready := False;
  Raster_Frag_Order.Clear;
  Audio_Frag_Order.Clear;
  Reset_Clock;
  DoStatus('sync restarted (%s)', [Reason_]);
end;

procedure TFFMPEG_Player_Sync_Tool3.Attach_Player(New_Player: TFFMPEG_Player_Extract_Tool; const Reason_: string);
begin
  FAudioTrans.Stop;
  Raster_Frag_Order.Clear;
  Audio_Frag_Order.Clear;

  { The backend choice belongs to the caller and survives the rebuild. }
  FBackend_Override := FAudioTrans.Backend_Override;

  DisposeObjectAndNil(FAudioTrans);
  DisposeObjectAndNil(FVideoTrans);

  Player := New_Player;
  FVideo_Codec_Stream := Player.Current_Video;
  FAudio_Codec_Stream := Player.Current_Audio;
  FVideoTrans := TFFMPEG_Player_Video_Transform.Create(Player, FOut_Width, FOut_Height);
  FAudioTrans := TFFMPEG_MiniAudio_Device.Create(Player);
  FAudioTrans.Set_Backend(FBackend_Override);

  FLive_Mode := Player.Live;
  if FLive_Mode then
      FMax_Audio_Lead := C3_Live_Max_Lead
  else
      FMax_Audio_Lead := C3_Max_Audio_Lead;

  Reset_Clock;
  DoStatus('sync attached to the new session (%s): %dx%d, video=%s, audio=%s',
    [Reason_, Player.Width, Player.Height,
    BoolToStr(FVideoTrans.Ready, True), BoolToStr(FAudioTrans.Ready, True)]);
end;

{ Seconds of media time. The sound device is authoritative while it plays,
  because it consumed exactly that much; the wall clock continues the same
  value when it does not, so the clock can switch sources without a step. }
function TFFMPEG_Player_Sync_Tool3.Clock_Time(): Double;
var
  now_: TTimeTick;
  pos, media_pos: Double;
begin
  if FPaused then
      exit(FClock_Media);
  { A seek sets the clock to the requested time and holds it there. The demuxer
    lands on a key frame at or before that time, and the pictures in between
    must be crossed, not presented: with a running clock they would all be
    shown "late" for a moment, with a frozen one they are dropped by the normal
    late rule and the landing is exact. }
  if FSeek_Settle then
    begin
      if GetTimeTick - FSeek_Tick > C3_Seek_Settle_Ms then
          FSeek_Settle := False
      else
        begin
          Result := FClock_Media;
          exit;
        end;
    end;
  if not FAnchored then
    begin
      Result := 0;
      exit;
    end;

  now_ := GetTimeTick;

  if FAudio_Clock and FAudioTrans.isPlaying then
    begin
      { Liveness of the endpoint: Played_Seconds counts every frame the card
        asked for, silence included. }
      pos := FAudioTrans.Played_Seconds;
      if pos > FAudio_Last_Pos + 0.000001 then
          FAudio_Stall_Tick := 0
      else if FAudio_Stall_Tick = 0 then
          FAudio_Stall_Tick := now_
      else if now_ - FAudio_Stall_Tick > C3_Stall_Release_Ms then
        begin
          { The device exists but consumes nothing (a suspended endpoint, a
            backend that slept). Keep the picture moving on the wall clock and
            hand the clock back only after the device really advances again.
            The handed-over value comes from the same source as the device
            clock - played frames - so the switch itself is not a step.

            The flag is what lets Clock_Time run on the wall while the stream
            still owns an audio codec. Without it the reading below this block
            finds no source at all, the clock stands still, the picture queue
            never drains, the reader - gated on that queue - never feeds the
            sound, and the file stays frozen for good after a pause (measured:
            paused at 6.840 s, resumed, clock still 6.840 s five seconds later,
            video queue 24, audio queue 0, nothing restarted the card). It is
            cleared again where the sound is flowing, on seek and on attach. }
          FAudio_Clock := False;
          FAudio_Starve_Wall := True;
          FClock_Media := FClock_Base_PTS + FAudioTrans.Played_Seconds;
          FClock_Tick := now_;
        end;
      FAudio_Last_Pos := pos;
      { The media position is watched for the diagnosis only. It used to own
        the clock, and that was the bug behind "the picture freezes while the
        sound keeps playing": Media_Seconds counts only frames that carried
        sound, so a starved card stands still, the clock stands still, the
        picture waits for a clock that will never move, the queue stops
        draining, and the reader - gated on that queue - never feeds the sound
        again. Silence is part of the timeline, not a hole in it. }
      media_pos := FAudioTrans.Media_Seconds;
      if media_pos > FAudio_Media_Pos + 0.000001 then
          FAudio_Media_Tick := 0
      else if FAudio_Media_Tick = 0 then
          FAudio_Media_Tick := now_
      else if now_ - FAudio_Media_Tick > C3_Audio_Starve_Ms then
        begin
          { Counted and reported, never acted upon: the played-frame clock keeps
            running through silence, so there is nothing to hand over. }
          inc(FAudio_Starve_Num);
          FAudio_Media_Tick := now_;
          if (FAudio_Starve_Num = 1) or ((FAudio_Starve_Num mod 30) = 0) then
              DoStatus('sound starved (card playing silence, media stuck at %.3f s): ' +
                'the clock keeps running on played frames, event %d',
                [FAudio_Base_PTS + media_pos, FAudio_Starve_Num]);
        end;
      FAudio_Media_Pos := media_pos;
      if FAudio_Clock then
        begin
          { Played_Seconds counts every frame the device asked for, silence
            included, so it is the timeline itself: it moves on the wall clock's
            pace no matter what the source delivers. Media_Seconds is kept
            beside it for the a/v reading - that difference is exactly how far
            the sound lags the picture after a starve. }
          FClock_Media := FClock_Base_PTS + FAudioTrans.Played_Seconds;
          FClock_Tick := now_;
        end;
    end;

  if not (FAudio_Clock and FAudioTrans.isPlaying) then
    begin
      { A stream that has sound but no running device must not be timed by the
        wall: the wall would run on while the sound is still queueing up, and
        the timeline would be wrong by exactly the start-up time. Only a source
        without sound, or a machine without a card, may run on the wall. }
      if (FAudio_Codec_Stream = nil) or
    ((not FAudioTrans.Sound_Ready) and (not FForce_Device_Clock)) or
    FAudio_Starve_Wall then
        begin
          { A live source that delivers nothing leaves the pipeline empty while
            the wall keeps ticking. Advancing through that hole makes the first
            picture of the next timeline arrive seconds "late" - the clock
            waited for media that was thrown away. The clock only moves while
            media is actually flowing: a gap freezes it where it stands, and it
            resumes from there when the stream comes back.

            Only a truly empty pipeline may freeze. With frames waiting in the
            queue the media exists, and freezing the clock there deadlocks the
            player: the picture waits for the clock, the clock waits for new
            input, and the input stops because the queue is full (measured: a
            live join showed shown=0 forever with 16 frames queued).

            A starved sound track is not a live gap: the picture must keep
            moving there, so the freeze rule does not apply to it. }
          if (not FAudio_Starve_Wall) and (Player <> nil) and Player.Live and
            (Raster_Frag_Order.Num <= 0) and (Audio_Frag_Order.Num <= 0) and
            (now_ - FLast_Media_Tick > C3_Starve_Freeze_Ms) then
            begin
              FClock_Tick := now_;
            end
          else
            begin
              FClock_Media := FClock_Media + (now_ - FClock_Tick) * 0.001 * FClock_Rate;
              FClock_Tick := now_;
            end;
        end;
    end;

  Result := FClock_Media;
end;

{ A picture jump is not a timeline change while a sound track exists: the
  sound owns the clock and the frame is simply shown or dropped against it. }
procedure TFFMPEG_Player_Sync_Tool3.Note_Video_Input(const PTS_: Double);
begin
  if FVideo_Seen and (FAudio_Codec_Stream = nil) then
    if (PTS_ < FVideo_In_PTS - C3_Jump_Back) or (PTS_ > FVideo_In_PTS + C3_Jump_Fwd) then
      begin
        if Confirm_Jump(PTS_) then
            Re_Anchor(PTS_, 'video timestamp jump')
        else
          begin
            // Unconfirmed timeline: do not let it reach the queue.
            inc(FDropped_Video);
            exit;
          end;
      end
    else
        FCand_Valid := False;
  FVideo_In_PTS := PTS_;
  FVideo_Seen := True;
  FLast_Media_Tick := GetTimeTick;
  if PTS_ > FLast_Media_PTS then
      FLast_Media_PTS := PTS_;
end;

{ Returns False when the fragment must be thrown away: it carries an
  unconfirmed timeline, or in file mode it is behind a clock the sound already
  played.

  In a live stream the second case is handled the other way round: media is
  the truth, so the clock is moved to the fragment. Dropping the fragments
  instead would leave the sound silent for as long as the source is behind,
  which never ends while both advance at the same rate. }
function TFFMPEG_Player_Sync_Tool3.Note_Audio_Input(const PTS_: Double): Boolean;
var
  now_: Double;
begin
  Result := True;
  if FAudio_Seen and ((PTS_ < FAudio_In_PTS - C3_Jump_Back) or (PTS_ > FAudio_In_PTS + C3_Jump_Fwd)) then
    begin
      if FLive_Mode then
        begin
          if not Confirm_Jump(PTS_) then
            begin
              inc(FDropped_Audio);
              exit(False);
            end;
          Re_Anchor(PTS_, 'audio timestamp jump');
        end
      else
        begin
          { File: one container, one timeline. A jump in the sound timestamps
            is a hole, not a new timeline. Two things must not happen here.
            Re-anchoring carried the clock forward by the length of the hole
            (measured 1.03 s after a 3 s gap) and dragged the picture with it.
            Holding the fragments behind Confirm_Jump was worse: a candidate
            needs three equal values, audio fragments step by milliseconds
            each, so every fragment was dropped for good and the sound never
            came back. Accept the fragment, keep the clock, and let the
            late/lead rules below judge it. }
          FAudio_In_PTS := PTS_;
        end;
    end
  else
      FCand_Valid := False;
  FAudio_Seen := True;

  if FAnchored then
    begin
      now_ := Clock_Time();
      if PTS_ + FAudioDelay < now_ - C3_Audio_Late then
        begin
          if FLive_Mode and FAudio_Clock and FAudioTrans.isPlaying and
            (PTS_ + FAudioDelay < now_ - C3_Live_Resync) then
            begin
              // Small lag is fine, a second is a stall: put the clock back on
              // the media instead of staying ahead of everything we receive.
              Re_Anchor(PTS_, 'clock fell behind the live edge');
            end
          else
            begin
              inc(FDropped_Audio);
              { Remember the timestamp of a fragment that was thrown away.
                Without this the next fragment is compared against the last one
                that was kept, looks like a jump, and re-anchors the clock for
                no reason: a decoder that could not keep up produced six bogus
                breaks and ran the film at 80 % speed. }
              FAudio_In_PTS := PTS_;
              exit(False);
            end;
        end;
    end;
  FAudio_In_PTS := PTS_;
  FLast_Media_Tick := GetTimeTick;
  if PTS_ > FLast_Media_PTS then
      FLast_Media_PTS := PTS_;
end;

procedure TFFMPEG_Player_Sync_Tool3.Process(Input: PCodec_Stream_);
var
  VF: TRaster_Frag;
  AF: TAudio_Frag;
  t: Double;
  copy_: TMRaster;
begin
  Last_Process_Is_Video := False;
  Last_Process_Is_Audio := False;
  if Input = nil then
      exit;

  if FVideoTrans.Ready and Input^.IsVideo and (Input = FVideo_Codec_Stream) then
    begin
      t := Input^.Last_Time;
      Note_Video_Input(t);
      VF.PTS := t;
      VF.VideoData := NewRaster();
      FVideoTrans.Transform(Input, VF.VideoData, True);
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
      if not Note_Audio_Input(t) then
          exit;
      if FAudioTrans.isPlaying then
        begin
          { Sound is flowing again after the clock was handed to the wall while
            the card consumed nothing: take it back, with the base moved so the
            clock value is identical at this instant. The base belongs to the
            played-frame counter, not to the media counter: after a starve the
            two differ by exactly the silence that was played, and using the
            media counter here is what once jumped the clock 33 s forward and
            froze the picture while the sound played on. }
          if (not FAudio_Clock) and FAudioTrans.Sound_Ready and FAnchored then
            begin
              FClock_Base_PTS := Clock_Time() - FAudioTrans.Played_Seconds;
              FAudio_Base_PTS := FClock_Base_PTS;
              FAudio_Clock := True;
              FAudio_Starve_Wall := False;
              FAudio_Last_Pos := FAudioTrans.Played_Seconds;
              FAudio_Media_Pos := FAudioTrans.Media_Seconds;
              FAudio_Media_Tick := 0;
              DoStatus('sound is flowing again, clock handed back to the device at %.3f s',
                [Clock_Time()]);
            end;
          { A hole in the sound leaves the content ahead of the device: the
            fragments that survive the late rule start seconds after where the
            device is playing. Correct the sound position (only that) so the
            panel and the a/v reading tell the truth; the clock is untouched,
            because the picture must not jump. Only after a starve: a device
            that simply runs a little slow accumulates pre-buffer, and relabelling
            that as sync would hide exactly the drift it exists to expose. }
          if FAnchored and (FAudio_Starve_Num > 0) and
            (t - (FAudio_Base_PTS + FAudioTrans.Media_Seconds) > C3_Audio_Content_Rebase) then
            begin
              DoStatus('sound content re-based from %.3f s to %.3f s (gap skipped)',
                [FAudio_Base_PTS + FAudioTrans.Media_Seconds, t]);
              FAudio_Base_PTS := t - FAudioTrans.Media_Seconds;
            end;
          { Ahead of the clock by more than the mode allows: for a file this is
            only a memory guard, for a live source it is the latency cap. }
          if FAnchored and (t > Clock_Time() + FMax_Audio_Lead) then
            begin
              inc(FDropped_Audio);
              exit;
            end;
          FAudioTrans.FlushFrame(Input);
          FAudio_Fed_PTS := t;
        end
      else
        begin
          AF.PTS := t;
          AF.AudioData := TMem64.Create;
          FAudioTrans.TransformTo(Input, AF.AudioData);
          while Audio_Frag_Order.Num >= C3_Max_Queued_Audio do
            begin
              Audio_Frag_Order.Next;
              inc(FDropped_Audio);
            end;
          Audio_Frag_Order.Push(AF);
          FAudio_Fed_PTS := t;
        end;
      Last_Process_Is_Audio := True;
      inc(Process_Audio_Num);
    end;
end;

procedure TFFMPEG_Player_Sync_Tool3.Set_Codec_Stream(Codec_Stream_: PCodec_Stream_);
begin
  if Codec_Stream_ = nil then
      exit;
  if Codec_Stream_^.IsVideo then
    begin
      FVideo_Codec_Stream := Codec_Stream_;
      Raster_Frag_Order.Clear;
    end
  else if Codec_Stream_^.IsAudio then
    begin
      FAudio_Codec_Stream := Codec_Stream_;
      Audio_Frag_Order.Clear;
    end;
  Reset_Clock;
end;

procedure TFFMPEG_Player_Sync_Tool3.Sync();
begin
  Sync(FAudioDelay, FSyncAccuracy);
end;

procedure TFFMPEG_Player_Sync_Tool3.Sync(AudioDelay_, Accuracy_: Double);
begin
  FAudioDelay := AudioDelay_;
  FSyncAccuracy := Accuracy_;
  FAudioTrans.Stop;
  Reset_Clock;
end;

{ Starts the device at the clock value given. Fragments already behind that
  value are dropped, the rest is pushed into the device before it starts, so
  the very first callback - which runs immediately - already has sound. }
function TFFMPEG_Player_Sync_Tool3.Try_Start_Audio(Now_: Double): Boolean;
begin
  Result := False;
  if not FAudioTrans.Ready then
      exit;
  { Prepare is where the card is opened; calling it here keeps a caller that
    only ever calls Update from needing to know about the device. }
  if not FAudioTrans.Prepared then
      FAudioTrans.Prepare;
  if not (FAudioTrans.Sound_Ready or FAudioTrans.Null_Clock) then
      exit;
  if FAudioTrans.isPlaying then
    begin
      FAlign_Ready := True;
      exit(True);
    end;
  if Audio_Frag_Order.Num <= 0 then
      exit;
  if (FAudio_Retry_Tick <> 0) and (GetTimeTick - FAudio_Retry_Tick < C3_Audio_Retry_Ms) then
      exit;

  { Start with a lead instead of at the very edge of the source. The clock is
    the media the card is playing, so a device that starts with an empty buffer
    pins the clock to the newest packet that arrived: every jitter of the
    network then makes the picture late. Held back, the sound stays a fraction
    of a second ahead of the clock and the picture has room to queue. }
  if (FAudio_Seen) and (FAudio_In_PTS - Audio_Frag_Order.Current^.Data.PTS < C3_Audio_Prebuffer) then
      exit;

  { Never start on sound that is far ahead of the clock: the clock would have
    to follow it and the picture would jump. Leave it queued and come back when
    the clock has walked up to it (see C3_Audio_Start_Max_Lead). }
  if Audio_Frag_Order.Current^.Data.PTS > Now_ + FAudioDelay + C3_Audio_Start_Max_Lead then
    begin
      if GetTimeTick - FAudio_Start_Log > 500 then
        begin
          FAudio_Start_Log := GetTimeTick;
          DoStatus('audio start held back: first fragment %.3f s, clock %.3f s, lead %.3f s',
            [Audio_Frag_Order.Current^.Data.PTS, Now_,
            Audio_Frag_Order.Current^.Data.PTS - Now_]);
        end;
      exit;
    end;

  while (Audio_Frag_Order.Num > 1) and
    (Audio_Frag_Order.Current^.Data.PTS + C3_Start_Tolerance < Now_ + FAudioDelay) do
    begin
      Audio_Frag_Order.Next;
      inc(FDropped_Audio);
    end;

  { AudioDelay positive takes the sound from later content without moving the
    clock: the base is shifted back by the same amount, so the clock value at
    the switch is still Now_. }
  FAudio_Base_PTS := Audio_Frag_Order.Current^.Data.PTS - FAudioDelay;
  { Starting fresh: content position and clock position coincide. }
  FClock_Base_PTS := FAudio_Base_PTS;
  FAudio_Last_Pos := 0;
  FAudio_Stall_Tick := 0;

  FAudioTrans.Clear;
  while Audio_Frag_Order.Num > 0 do
    begin
      FAudioTrans.Flush(Audio_Frag_Order.Current^.Data.AudioData);
      Audio_Frag_Order.Next;
    end;

  if FAudioTrans.Play(True) then
    begin
      { Only a real card may own the clock. The Null backend simulates a device
        on an OS timer and runs measurably slow (measured 3 % over 13 s), so
        handing the timeline to it would play a two hour film three minutes
        late. With Null the picture keeps the wall clock and the sound is fed
        as a consumer only, which is also what makes the queue drain. }
      FAudio_Clock := FAudioTrans.Sound_Ready or FForce_Device_Clock;
      FAudio_Starve_Wall := False;
      FAudio_Media_Pos := 0;
      FAudio_Media_Tick := 0;
      FAlign_Ready := True;
      FAudio_Retry_Tick := 0;
      FAudio_Fail_Logged := False;
      { The switch to the device must not step the clock backwards when the
        sound joins a picture that is already running. Judge it on the clock
        base, not the content base: content may legitimately be ahead after a
        hole, and the clock must not follow it there. }
      if FClock_Base_PTS > FClock_Media then
        begin
          if FClock_Base_PTS - FClock_Media > 0.05 then
              DoStatus('audio start moves the clock %.3f s forward ' +
                '(base %.3f, clock %.3f, now %.3f)',
                [FClock_Base_PTS - FClock_Media, FClock_Base_PTS, FClock_Media, Now_]);
          FClock_Media := FClock_Base_PTS;
        end
      else if FClock_Base_PTS + 1.0 < FClock_Media then
        begin
          { The stream is a whole second behind the clock - the device could
            not follow a break. Following the sound back is the only way both
            agree again; dropping every fragment until the source catches up
            would leave the viewer with silence. }
          DoStatus('sound starts %.3f s behind the clock, following it back', [FClock_Media - FClock_Base_PTS]);
          FClock_Media := FClock_Base_PTS;
        end;
      FClock_Tick := GetTimeTick;
      Result := True;
      DoStatus('audio starts at %.3f s on %s (clock %.3f s, offset %.3f s)',
        [FAudio_Base_PTS, FAudioTrans.Backend, Now_, FAudio_Base_PTS - Now_]);
    end
  else
    begin
      FAudio_Retry_Tick := GetTimeTick;
      if not FAudio_Fail_Logged then
        begin
          FAudio_Fail_Logged := True;
          DoStatus('audio start failed, will retry');
        end;
    end;
end;

function TFFMPEG_Player_Sync_Tool3.Audio_Lead_Seconds: Double;
begin
  { How far the reader is into the sound track against the clock. It has to be
    the position the reader has reached, not the position that was fed to the
    device: a fragment the sync tool throws away is still read, and the fed
    position then stands still while the reader walks on. A reader gate built
    on the fed position therefore never closes - measured: the sound position
    ran to 88 s while the clock was at 13 s, every fragment beyond ten seconds
    was dropped as early, and the sound never came back. }
  if FAudio_Seen then
      Result := FAudio_In_PTS - Clock_Time()
  else
      Result := FAudio_Fed_PTS - Clock_Time();
end;

function TFFMPEG_Player_Sync_Tool3.Master_Seconds: Double;
begin
  Result := Clock_Time();
end;

function TFFMPEG_Player_Sync_Tool3.Audio_Gap_Seconds: Double;
begin
  if (not FAudioTrans.Ready) or (FAudio_Codec_Stream = nil) or (not FAudio_Seen) or (not FAnchored) then
      exit(-1);
  Result := Clock_Time() - FAudio_In_PTS;
end;

{ Media time the sound has really reached. The device counts only frames that
  carried sound (silence is not media), so this moves at exactly the rate of
  the audio track and stalls when the source stalls - a frame accurate answer
  to "where is the sound now", independent of the picture. Without a sound
  track, or while no device exists, the clock stands in for it. }
function TFFMPEG_Player_Sync_Tool3.Get_Audio_Play_PTS_: Double;
begin
  if (FAudio_Codec_Stream = nil) or
    ((not FAudioTrans.Sound_Ready) and (not FForce_Device_Clock)) then
    begin
      { No real device: nothing can be heard, so the sound has no position of
        its own to measure. Reporting the clock keeps the number meaningful
        ("the sound is where the picture is") instead of pinning it at zero,
        which would look like a permanently broken sync. Audio_Measured says
        whether the value was measured or assumed. }
      exit(Clock_Time());
    end;
  Result := FAudio_Base_PTS + FAudioTrans.Media_Seconds;
end;

{ True when the sound position is a measurement: a device exists and it is
  really consuming frames. Only then can the presentation error be judged from
  the sound side. }
function TFFMPEG_Player_Sync_Tool3.Audio_Measured: Boolean;
begin
  Result := (FAudio_Codec_Stream <> nil) and
    (FAudioTrans.Sound_Ready or FForce_Device_Clock) and FAudio_Clock;
end;

{ The audio track is being consumed (by a card or by the Null clock), so the
  queue drains and the picture can follow it. This is a plumbing fact, not a
  measurement of the sound position. }
function TFFMPEG_Player_Sync_Tool3.Audio_Running: Boolean;
begin
  Result := (FAudio_Codec_Stream <> nil) and
    (FAudioTrans.Sound_Ready or FAudioTrans.Null_Clock) and FAudioTrans.isPlaying;
end;

{ How far the decoded sound sits ahead of the newest decoded picture. On a
  healthy stream this is the audio prebuffer and nothing else: a value that
  stays put proves both tracks are demuxed and queued in step, which is
  measurable without any sound card. -1 when either side is missing. }
function TFFMPEG_Player_Sync_Tool3.Data_Lag_Seconds: Double;
begin
  if (FAudio_Codec_Stream = nil) or (FVideo_Codec_Stream = nil) or
    (not FAudio_Seen) or (not FVideo_Seen) then
      exit(-1);
  Result := FAudio_In_PTS - FVideo_In_PTS;
end;

{ One inspection every C3_Drift_Period_Ms. The inspector compares the media
  time on screen with the media time the sound has reached, and does something
  about it: a small error is removed by running the clock slightly fast or slow
  for a couple of seconds (no frame is repeated and no frame is skipped), a
  large error is removed in one step by moving the clock onto the sound, and
  the queue then drops whatever is stale by itself.

  This is the backstop the long runs need: a film watched to the end, a channel
  left open for hours. Without it a tiny rate difference between the two
  tracks (resampling, a card running at 47990 Hz instead of 48000) turns into
  a visible offset after twenty minutes. }
procedure TFFMPEG_Player_Sync_Tool3.Check_Drift();
var
  now_: TTimeTick;
  err, rate, lead, dev: Double;
begin
  if RealTimeMode then
    begin
      FClock_Rate := 1.0;
      exit;
    end;
  if (FAudio_Codec_Stream = nil) or (not FAnchored) then
    begin
      FClock_Rate := 1.0;
      exit;
    end;

  now_ := GetTimeTick;
  if (FDrift_Tick <> 0) and (now_ - FDrift_Tick < C3_Drift_Period_Ms) then
      exit;
  FDrift_Tick := now_;

  { Case 1: a real card is running, so the sound has a measured position. }
  if FAudioTrans.Sound_Ready and FAudio_Clock then
    begin
      err := FShown_PTS - Get_Audio_Play_PTS_();
      FDrift_Last := err;
      if Abs(err) > Abs(FDrift_Worst) then
          FDrift_Worst := err;

      if Abs(err) > C3_Drift_Hard then
        begin
          { A whole period passed and the error only grew: rate bending cannot
            fix this. Put the clock where the sound is and let the queue shed
            frames. }
          inc(FDrift_Fix_Num);
          FClock_Media := Get_Audio_Play_PTS_();
          FClock_Tick := now_;
          FClock_Rate := 1.0;
          DoStatus('drift %.3f s after %d ms: clock moved onto the sound (fix #%d)',
            [err, C3_Drift_Period_Ms, FDrift_Fix_Num]);
          exit;
        end;

      if Abs(err) > C3_Drift_Soft then
        begin
          rate := 1.0 + err / C3_Slew_Window;
          if rate > 1.0 + C3_Slew_Max then
              rate := 1.0 + C3_Slew_Max;
          if rate < 1.0 - C3_Slew_Max then
              rate := 1.0 - C3_Slew_Max;
          if FClock_Rate <> rate then
              inc(FDrift_Fix_Num);
          FClock_Rate := rate;
          DoStatus('drift %.1f ms: clock rate set to %.3f for the next %d ms',
            [err * 1000, rate, C3_Drift_Period_Ms]);
        end
      else
          FClock_Rate := 1.0;
      exit;
    end;

  { Case 2: no card, the picture owns the clock. That clock is the wall, which
    is accurate by definition, so it must NOT be bent: a slow decoder makes the
    sound queue thin out, and correcting the clock towards it was measured to
    feed back - the clock fell to 80 % of real time and the picture fell with
    it. Here the lead is only observed and reported, and a decoder that cannot
    keep up is named as such. }
  if not Audio_Running then
    begin
      FClock_Rate := 1.0;
      exit;
    end;
  lead := FAudio_In_PTS - Clock_Time();
  if not FLead_Valid then
    begin
      FLead_Ref := lead;
      FLead_Valid := True;
      exit;
    end;

  dev := lead - FLead_Ref;
  FDrift_Last := dev;
  if Abs(dev) > Abs(FDrift_Worst) then
      FDrift_Worst := dev;

  if Abs(dev) > C3_Lead_Drift then
    begin
      if not FLead_Warned then
        begin
          FLead_Warned := True;
          DoStatus('sound buffer is %.2f s off its start: the picture is not ' +
            'keeping up with the source (decode or render bound)', [dev]);
        end;
    end
  else
      FLead_Warned := False;
  FClock_Rate := 1.0;
end;

function TFFMPEG_Player_Sync_Tool3.Update(raster: TRaster): Boolean;
var
  curr: Double;
  late: Double;
begin
  Result := False;
  { Watchdog counters. They are read from another thread without a lock, so a
    torn read is possible but harmless: they are used to answer one question -
    did Update run, and did it present anything - not to steer playback. }
  inc(FUpdate_Calls);

  if Raster_Frag_Order.Num <= 0 then
    begin
      { No picture is queued. That is normal for a sound only source, and it is
        also what a live video source looks like while it waits for its first
        keyframe - in both cases the sound must keep running, otherwise the
        caller's loop fills the queue and stops reading. }
      if FAudioTrans.Ready then
        begin
          if (not FAnchored) and (Audio_Frag_Order.Num > 0) then
              Anchor_At(Audio_Frag_Order.Current^.Data.PTS);
          if FAnchored then
            begin
              if not FAudioTrans.isPlaying then
                  Try_Start_Audio(Clock_Time());
              if FAudioTrans.isPlaying then
                while Audio_Frag_Order.Num > 0 do
                  begin
                    FAudioTrans.Flush(Audio_Frag_Order.Current^.Data.AudioData);
                    Audio_Frag_Order.Next;
                  end;
            end;
        end;
      exit;
    end;

  if FRealTimeMode then
    begin
      { Realtime: present the newest decoded frame and throw the backlog away.
        Nothing paces this mode - no sound device and no clock - so the picture
        advances as fast as it decodes. }
      FShown_PTS := Raster_Frag_Order.Current^.Data.PTS;
      { Both diagnostics hold the fragment PTS: their difference is not an A/V
        error in a mode that has no clock. }
      FShown_Master := FShown_PTS;
      if not FAnchored then
          Anchor_At(FShown_PTS)
      else
          FClock_Media := FShown_PTS;
      FClock_Tick := GetTimeTick;
      { Swap under the raster's own lock. SwapInstance is a plain pointer
        exchange with no lock of its own, and the window thread draws the same
        raster: without this the painter could read the new bits with the old
        width and height, which is a race that shows up as a wrong or endlessly
        long scaling pass - a frozen picture with the sound still playing. The
        lock covers the exchange only, never a decode. }
      LockObject(raster);
      try
          raster.SwapInstance(Raster_Frag_Order.Current^.Data.VideoData);
      finally
          UnLockObject(raster);
      end;
      inc(FShow_Count);
      FLast_Show_Tick := GetTimeTick;
      Raster_Frag_Order.Clear;
      Audio_Frag_Order.Clear;
      exit(True);
    end;

  if not FAnchored then
    begin
      { The first frame that reaches the queue anchors the timeline. A live
        source anchors at the join point, not at zero. }
      Anchor_At(Raster_Frag_Order.Current^.Data.PTS);
    end;

  curr := Clock_Time();

  { Safety net for a file: the clock may never outrun the newest picture that
    was decoded. A healthy clock trails the queue by a fraction of a second; if
    it leads by more than C3_Clock_Lead_Max the clock is the thing that went
    wrong, not the source. Measured on a starved card hand-back: the clock
    jumped 33 s forward while the queue held pictures of 12 s, and the window
    sat still for the rest of the run while the sound played on - exactly the
    "picture frozen, sound keeps playing" report. Pull the clock back, keep the
    device base in step so the next Clock_Time does not jump again, and say so.
    Only while pictures are queued: after the last frame the clock may run to
    the end of the sound track, which is not a fault. }
  if (not FLive_Mode) and (Raster_Frag_Order.Num > 0) and FVideo_Seen and
    (curr > FLast_Media_PTS + C3_Clock_Lead_Max) then
    begin
      DoStatus('clock %.3f s runs %.1f s past the newest picture %.3f s: ' +
        'pulling it back to the picture', [curr, curr - FLast_Media_PTS, FLast_Media_PTS]);
      FClock_Media := FLast_Media_PTS;
      FClock_Tick := GetTimeTick;
      if FAudio_Clock then
          FClock_Base_PTS := FClock_Media - FAudioTrans.Played_Seconds;
      curr := FClock_Media;
    end;

  { The sound joins after the picture: align it to whatever the clock reads
    now, so a late start costs one window instead of the whole stream. }
  if (not FAlign_Ready) and Try_Start_Audio(curr) then
      curr := Clock_Time();

  { Fragments decoded before the device started go to it now. }
  if FAlign_Ready and FAudioTrans.isPlaying then
    while Audio_Frag_Order.Num > 0 do
      begin
        FAudioTrans.Flush(Audio_Frag_Order.Current^.Data.AudioData);
        Audio_Frag_Order.Next;
      end;

  { A device that was handed sound and consumed none of it for a while is
    re-armed at the current clock instead of staying silent. }
  if FAlign_Ready and FAudioTrans.isWaiting and
    (FAudio_Stall_Tick <> 0) and
    (GetTimeTick - FAudio_Stall_Tick > C3_Audio_Restart_Ms) and
    (FAudio_Fed_PTS > FClock_Media + 0.2) then
    begin
      DoStatus('sound device stalled at %.3f s, re-arming',
        [FAudio_Base_PTS + FAudioTrans.Played_Seconds]);
      FAudioTrans.Stop;
      FAlign_Ready := False;
      FAudio_Clock := False;
      FAudio_Retry_Tick := 0;
      if Try_Start_Audio(curr) then
          curr := Clock_Time();
    end;

  { Release the hold taken by Seek_To. Evaluated here, once per round, and not
    only when a picture is swapped out: while the hold is on the clock stands
    still, so no further picture is swapped, and a release test living only in
    that branch deadlocks itself until the timeout (measured: a still picture
    for the whole three seconds).

    A real card must first be consuming the new position - otherwise the wall
    clock runs ahead of a sound that still needs its prebuffer and the first
    second after the jump reads as a large A/V error. On a machine without a
    card the Null backend drives nothing that is observable this way, so there
    it is enough that decoding kept up and the picture queue is stacked. }
  if FSeek_Settle then
    begin
      if not FAudioTrans.Sound_Ready then
        begin
          { Wait for the queue to start at the requested place: the demuxer
            lands on a key frame that may be seconds earlier, and the frames
            between it and the target are thrown away while the clock stands
            still (measured: 3 s of pictures dropped on one jump). Releasing
            before that walk is over ran the first second visibly behind
            (-453 ms). }
          if (GetTimeTick - FSeek_Tick > C3_Seek_Settle_Ms) or
            ((Raster_Frag_Order.Num >= C3_Seek_Queue_Frames) and
            (Raster_Frag_Order.Current^.Data.PTS >= FSeek_To - 0.05)) then
              FSeek_Settle := False;
        end
      else if FAudioTrans.isPlaying or
        (FAudioTrans.Frames_Played <> FSeek_Audio_Frames) or
        (GetTimeTick - FSeek_Tick > C3_Seek_Settle_Ms) then
          FSeek_Settle := False;
    end;

  { The margin a frame may be behind the clock and still be shown. While a seek
    is settling the margin is one frame, not the normal 0.2 s: the landing must
    be the picture the viewer asked for, not a fifth of a second earlier. }
  if FSeek_Settle then
      late := 0.02
  else
    begin
      late := FSyncAccuracy;
      if late < C3_Late_Drop then
          late := C3_Late_Drop;
    end;

  { In a live stream a picture that is seconds ahead of the clock is latency
    the viewer would feel. Skipping it - rather than moving the clock to it -
    keeps the sound device the only owner of time. The last queued frame is
    dropped too: it may be all that is left of a dead timeline and would
    otherwise block the clock forever. }
  if FLive_Mode then
    while (Raster_Frag_Order.Num > 0) and
      (Raster_Frag_Order.Current^.Data.PTS > curr + C3_Live_Max_Lead) do
      begin
        Raster_Frag_Order.Next;
        inc(FDropped_Video);
        if Raster_Frag_Order.Num <= 0 then
            exit;
      end;

  { Everything the clock has already passed is skipped. After a network gap
    this is what keeps a live picture at the live edge instead of replaying
    the gap.

    The last queued frame is normally kept: dropping it would leave the window
    black until the decoder produces the next one. Right after a seek that
    rule is wrong - the first pictures come from the key frame the demuxer
    landed on, which is at or before the requested time, and showing one of
    them flashes a second of the position the viewer just left. While the seek
    is settling the whole backlog is skipped instead. }
  while (Raster_Frag_Order.Num > 0) and
    (Raster_Frag_Order.Current^.Data.PTS < curr - late) do
    begin
      if (Raster_Frag_Order.Num <= 1) and ((not FSeek_Settle) or FLive_Mode) then
          break;
      Raster_Frag_Order.Next;
      inc(FDropped_Video);
      if Raster_Frag_Order.Num <= 0 then
          exit;
    end;

  if Raster_Frag_Order.Current^.Data.PTS <= curr + C3_Show_Margin then
    begin
      FShown_PTS := Raster_Frag_Order.Current^.Data.PTS;
      FShown_Master := curr;
      { Hold on to the clock, not to a picture: when the presented frame stays
        more than a second away from the clock for half a second, the timeline
        of this socket can no longer be trusted (an mpegts demuxer reorders by
        timestamp, so the tail of the stream that was replaced keeps mixing with
        the new one). A reopen on a fresh socket is the only clean cure, and the
        caller is told so instead of leaving the viewer with a stale picture. }
      if FLive_Mode and (Abs(FShown_PTS - curr) > C3_Lock_Lost) then
        begin
          if (FLock_Lost_Tick = 0) then
              FLock_Lost_Tick := GetTimeTick
          else if (not FBreak_Storm) and
            (GetTimeTick - FLock_Lost_Tick > C3_Lock_Lost_Ms) then
            begin
              FBreak_Storm := True;
              DoStatus('picture and clock disagree by %.2f s, the session needs a reopen',
                [FShown_PTS - curr]);
            end;
        end
      else
          FLock_Lost_Tick := 0;
      { The hold, if still on, is released at the top of the next round. }
      LockObject(raster);
      try
          raster.SwapInstance(Raster_Frag_Order.Current^.Data.VideoData);
      finally
          UnLockObject(raster);
      end;
      Raster_Frag_Order.Next;
      inc(FShow_Count);
      FLast_Show_Tick := GetTimeTick;
      { Judge the presentation, then inspect the drift on its own cadence. The
        check is cheap and rate limited inside. }
      Check_Drift();
      Result := True;
    end;
end;

end.
