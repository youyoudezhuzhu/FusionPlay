//! `FusionPlayCore.exe` entry point.
//!
//! Owns the process lifecycle only: parse the CLI, install logging, start the
//! runtime, pump NDJSON commands from stdin and emit NDJSON events through a
//! [`StdioUiSink`]. All business logic lives in [`fusionplay_windows::app`].

mod update_cli;

use std::io::{BufRead, IsTerminal};
use std::path::PathBuf;
use std::sync::Arc;

use fusionplay_windows::app::StartError;
use fusionplay_windows::logging;
use fusionplay_windows::ui::{StdioUiSink, UiSink};
use fusionplay_windows::ui_protocol::{LogLevel, UiCommand};
use fusionplay_windows::{AppRuntime, RuntimeConfig, VERSION};

struct CliArgs {
    data_dir: Option<PathBuf>,
    null_audio: bool,
    output_device: Option<String>,
    force_disable_airplay: bool,
    force_disable_dlna: bool,
    force_disable_miplay: bool,
    airplay_latency_ms: Option<u32>,
    log_level: String,
    list_devices: bool,
    show_version: bool,
    show_help: bool,
}

fn parse_args() -> Result<CliArgs, String> {
    let mut args = CliArgs {
        data_dir: None,
        null_audio: false,
        // Allow an environment override so a desktop host launched by the UI
        // (which passes no arguments) can target a specific speaker.
        output_device: std::env::var("FUSIONPLAY_OUTPUT_DEVICE")
            .ok()
            .map(|value| value.trim().to_owned())
            .filter(|value| !value.is_empty()),
        force_disable_airplay: false,
        force_disable_dlna: false,
        force_disable_miplay: false,
        airplay_latency_ms: std::env::var("FUSIONPLAY_AIRPLAY_LATENCY_MS")
            .ok()
            .and_then(|value| value.trim().parse::<u32>().ok()),
        log_level: "info".to_owned(),
        list_devices: false,
        show_version: false,
        show_help: false,
    };
    let mut iterator = std::env::args().skip(1);
    while let Some(argument) = iterator.next() {
        match argument.as_str() {
            "--data-dir" => {
                args.data_dir = Some(PathBuf::from(
                    iterator.next().ok_or("--data-dir 缺少值")?,
                ));
            }
            "--null-audio" => args.null_audio = true,
            "--output-device" => {
                args.output_device = Some(iterator.next().ok_or("--output-device 缺少值")?);
            }
            "--no-airplay" => args.force_disable_airplay = true,
            "--no-dlna" => args.force_disable_dlna = true,
            "--no-miplay" => args.force_disable_miplay = true,
            "--airplay-latency-ms" => {
                let value = iterator.next().ok_or("--airplay-latency-ms 缺少值")?;
                args.airplay_latency_ms = Some(
                    value
                        .trim()
                        .parse::<u32>()
                        .map_err(|_| format!("--airplay-latency-ms 不是合法整数：{value}"))?,
                );
            }
            "--log-level" => {
                args.log_level = iterator.next().ok_or("--log-level 缺少值")?;
            }
            "--list-devices" => args.list_devices = true,
            "--version" | "-V" => args.show_version = true,
            "--help" | "-h" => args.show_help = true,
            other => return Err(format!("未知参数：{other}")),
        }
    }
    Ok(args)
}

fn print_help() {
    println!(
        "FusionPlayCore {VERSION}\n\
         FusionPlay Windows 接收端侧车（AirPlay 2 / DLNA / 小米妙播）\n\n\
         用法：FusionPlayCore.exe [选项]\n\n\
           --data-dir <dir>          状态目录（默认 %LOCALAPPDATA%\\FusionPlay）\n\
           --null-audio              不使用真实音频设备（测试/无声卡）\n\
           --output-device <name>    指定音频输出设备（默认系统默认设备，\n\
                                     也可用环境变量 FUSIONPLAY_OUTPUT_DEVICE）\n\
           --no-airplay              本次启动禁用 AirPlay\n\
           --no-dlna                 本次启动禁用 DLNA\n\
           --no-miplay               本次启动禁用小米妙播\n\
           --airplay-latency-ms <ms>  AirPlay 2 广告延迟（默认 2000，低延迟可试 500–1000）\n\
           --log-level <level>       trace|debug|info|warn|error（默认 info）\n\
           --list-devices            列出所有音频输出设备名称与 ID\n\
           --check-update            检查 Windows 稳定版更新\n\
           --save-update <tag> <dir> 下载并校验安装程序\n\
           --version                 打印版本号\n\
           --help                    显示本帮助\n\n\
         协议通过 stdin/stdout 的 NDJSON 与 UI 通信，详见 docs/WINDOWS_ARCHITECTURE.md。"
    );
}


/// Print every output endpoint as `<name>\t<id>`; used to pick a value for
/// `--output-device` / `FUSIONPLAY_OUTPUT_DEVICE` when the Windows default is
/// a virtual cable rather than the speakers.
fn print_output_devices() {
    use cpal::traits::{DeviceTrait, HostTrait};

    let host = cpal::default_host();
    match host.output_devices() {
        Ok(devices) => {
            for device in devices {
                let name = device
                    .description()
                    .map(|description| description.name().to_string())
                    .unwrap_or_default();
                let id = device.id().map(|id| id.to_string()).unwrap_or_default();
                println!("{name}\t{id}");
            }
        }
        Err(error) => eprintln!("无法枚举音频输出设备：{error}"),
    }
}

fn main() {
    let args: Vec<_> = std::env::args_os().skip(1).collect();
    if args.first().is_some_and(|cmd| cmd == "--check-update" || cmd == "--save-update") {
        if let Err(error) = update_cli::run(&args) {
            println!("{}", serde_json::json!({"error":format!("{error:#}")}));
            std::process::exit(1);
        }
        return;
    }
    let args = match parse_args() {
        Ok(args) => args,
        Err(message) => {
            eprintln!("{message}");
            // stdout is the event channel; argument errors still surface as a
            // fatal event so a graphical launcher can show them.
            let ui = StdioUiSink::new();
            ui.fatal(&message, 1);
            std::process::exit(1);
        }
    };
    if args.show_help {
        print_help();
        return;
    }
    if args.show_version {
        println!("FusionPlayCore {VERSION}");
        return;
    }
    if args.list_devices {
        print_output_devices();
        return;
    }

    let data_dir = args
        .data_dir
        .clone()
        .unwrap_or_else(fusionplay_windows::windows_api::default_data_dir);
    if let Err(error) = std::fs::create_dir_all(&data_dir) {
        eprintln!("无法创建状态目录 {}：{error}", data_dir.display());
    }
    let log_file = data_dir.join("logs").join("fusionplay.log");
    if let Err(error) = logging::init(&args.log_level, &log_file) {
        eprintln!("无法初始化日志：{error:#}");
    }
    let previous = std::panic::take_hook();
    std::panic::set_hook(Box::new(move |panic| {
        logging::append_line(&format!("PANIC {panic}"));
        previous(panic);
    }));

    let ui = StdioUiSink::new();
    let interactive = std::io::stdin().is_terminal();
    let config = RuntimeConfig {
        data_dir,
        log_file,
        null_audio: args.null_audio,
        output_device: args.output_device.clone(),
        force_disable_airplay: args.force_disable_airplay,
        force_disable_dlna: args.force_disable_dlna,
        force_disable_miplay: args.force_disable_miplay,
        log_level: args.log_level.clone(),
        airplay_latency_ms: args.airplay_latency_ms,
    };

    let runtime = match AppRuntime::start(config, Arc::clone(&ui) as Arc<dyn UiSink>) {
        Ok(runtime) => runtime,
        Err(StartError::AlreadyRunning) => {
            ui.fatal("FusionPlay 已在运行", 2);
            std::process::exit(2);
        }
        Err(StartError::Other(error)) => {
            let message = format!("{error:#}");
            ui.fatal(&message, 1);
            std::process::exit(1);
        }
    };

    if interactive {
        eprintln!("FusionPlayCore {VERSION} 已启动；从 stdin 读取 NDJSON 命令。");
    }
    ui.ready(runtime.ready_info());

    let stdin = std::io::stdin();
    let mut lines = stdin.lock().lines();
    loop {
        match lines.next() {
            Some(Ok(line)) => {
                let trimmed = line.trim();
                if trimmed.is_empty() {
                    continue;
                }
                match serde_json::from_str::<UiCommand>(trimmed) {
                    Ok(command) => {
                        let request_id = command.request_id.clone();
                        let name = command.command.clone();
                        let is_shutdown = name == "shutdown";
                        let outcome = runtime.handle_command(command);
                        if !outcome.ok {
                            logging::append_line(&format!(
                                "ERROR command={name} {}",
                                outcome.message.as_deref().unwrap_or("unknown error"),
                            ));
                        }
                        if let Some(request_id) = request_id {
                            ui.response(
                                Some(request_id.as_str()),
                                &name,
                                outcome.ok,
                                outcome.message.as_deref(),
                            );
                        }
                        if is_shutdown {
                            break;
                        }
                    }
                    Err(error) => {
                        ui.log(
                            LogLevel::Warning,
                            "host",
                            &format!("无法解析 UI 命令（{} 字节）：{error}", trimmed.len()),
                        );
                    }
                }
            }
            Some(Err(error)) => {
                ui.log(LogLevel::Warning, "host", &format!("读取 stdin 失败：{error}"));
                break;
            }
            None => break,
        }
    }

    runtime.shutdown();
    ui.exiting("shutdown");
}
