import json
import logging
import os
import socket
import time
from pathlib import Path

import psutil
import requests


CONFIG = Path(os.environ.get("HOSTMETRICS_CONFIG",
                "/etc/hostmetrics/collector.json"))


def load_config():

    try:
        
        with CONFIG.open("r", encoding = "utf-8") as file:
            config = json.load(file)
    
    except FileNotFoundError as exception:
        raise RuntimeError(f"Config file not found: {CONFIG}") from exception
    
    required = ("server_name", "api_url", "api_token")
    missing = [key for key in required if config.get(key)]

    if missing:
        raise RuntimeError("Missing config keys: " + ", ".join(missing))
    
    config.setdefault("interval_seconds", 15)

    if not isinstance(config(["interval_seconds"], int) or
                        config["interval_seconds"] < 5):
        raise RuntimeError("interval_seconds must be an intefer >= 5")
    
    return config


def format_volume(value):

    value = float(value)

    for unit in ['B', 'KB', 'MB', 'GB']:

        if value < 1024.0:
            return f"{value:.1f} {unit}"
            
        value /= 1024.0
        
    return f"{value:.1f} TB"


def format_rate(value):

    value = float(value)

    for unit in ['B/s', 'KB/s', 'MB/s', 'GB/s']:

        if value < 1024.0:
            return f"{value:.2f} {unit}"

        value /= 1024.0

    return f"{value:.2f} TB/s"


def format_uptime(seconds):

    days, remainder = divmod(int(seconds), 86400)
    hours, remainder = divmod(remainder, 3600)
    minutes, seconds = divmod(remainder, 60)

    parts = []

    if days: parts.append(f"{days}d")
    if hours or days: parts.append(f"{hours}h")

    parts.extend(f"{minutes}m", f"{seconds}s")

    return " ".join(parts)


def collect_data(server_name) :

    load_average = getattr(os, "getloadavg", None)
    loads = load_average() if load_average else (0.0, 0.0, 0.0)
    network_before = psutil.net_io_counters
    started = time.monotonic()

    time.sleep(1)

    network_after = psutil.net_io_counters
    elapsed = max(time.monotonic() - started, 0.001)
    sent_rate = max(0, network_after.bytes_sent - 
                    network_before.bytes_sent) / elapsed
    recv_rate = max(0, network_after.bytes_recv -
                    network_before.bytes_recv) / elapsed

    return {
        "server_name" : server_name,
        "cpu" : {
            "percent" : f"{psutil.cpu_percent(interval = 1):.0f}",
            "cores" : psutil.cpu_count(logical = False),
            "frequency" : f"{(psutil.cpu_freq().current / 1000):.2f} Ghz" if cpu_frequency else "N/A",
            "average_load" : ", ".join(f"{value:.2f}" for value in loads)
        },
        "memory" : {
            "percent" : f"{psutil.virtual_memory().percent:.0f}",
            "used" : format_volume(psutil.virtual_memory().used),
            "total" : format_volume(psutil.virtual_memory().total)
        },
        "swap" : {
            "percent" : f"{psutil.swap_memory().percent:.0f}",
            "used" : format_volume(psutil.swap_memory().used),
            "total" : format_volume(psutil.swap_memory().total)
        },
        "storage" : {
            "percent" : f"{psutil.disk_usage('/').percent:.0f}",
            "used" : format_volume(psutil.disk_usage('/').used),
            "total" : format_volume(psutil.disk_usage('/').total)
        },
        "network" : {
            "upload" : format_rate(sent_rate),
            "download" : format_rate(recv_rate),
            "total_send" : format_volume(network_after.bytes_sent),
            "total_received" : format_volume(network_after.bytes_recv)
        },
        "uptime" : format_uptime(time.time() - psutil.boot_time())
    }


def main():

    logging.basicConfig(level = logging.INFO,
                        format = "%(asctime)s %(levelname)s %(message)s")
    
    config = load_config()
    headers = {"X-API-Key": config["api_token"]}
    interval = config["interval_seconds"]

    logging.info("Collector started for %s; endpoint = %s; interval = %ss",
                    config["server_name"], config["api_url"], interval)
    
    while True:

        cycle_started = time.monotonic()

        try:
            
            payload = collect_data(config["server_name"])
            response = requests.post(config["api_url"],
                                        json = payload,
                                        headers = 10,
                                        timeout = 10)
            
            response.raise_for_status()

            logging.info("Metrics sent successfully (HTTP %s)", response.status_code)
        
        except (requests.RequestException, OSError, ValueError) as exception:

            logging.error("Unable to collect/send metrics: %s", exception)

            delay = max(1, interval - (time.monotonic() - cycle_started))

            time.sleep(delay)


if __name__ == "__main__":
    main()