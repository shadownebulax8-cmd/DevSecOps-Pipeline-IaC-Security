#!/usr/bin/env python3
"""
ChatOps Alert Engine
Handles sending formatted alerts to various chat platforms (Slack, Teams, Discord)
"""

import json
import logging
import os
import requests
import time
from datetime import datetime
from enum import Enum
from typing import Dict, List, Optional
from dataclasses import dataclass, asdict

# Configure logging
logging.basicConfig(level=logging.INFO)
logger = logging.getLogger(__name__)

class AlertLevel(Enum):
    INFO = "info"
    WARNING = "warning"
    ERROR = "error"
    CRITICAL = "critical"

class ChatPlatform(Enum):
    SLACK = "slack"
    TEAMS = "teams"
    DISCORD = "discord"
    ROCKETCHAT = "rocketchat"

@dataclass
class Alert:
    title: str
    message: str
    level: AlertLevel
    timestamp: str
    source: str
    details: Optional[Dict] = None
    actions: Optional[List[Dict]] = None

class ChatOpsAlertBot:
    def __init__(self):
        # Configuration from environment variables
        self.slack_webhook = os.getenv('SLACK_WEBHOOK_URL')
        self.teams_webhook = os.getenv('TEAMS_WEBHOOK_URL')
        self.discord_webhook = os.getenv('DISCORD_WEBHOOK_URL')
        self.rocketchat_webhook = os.getenv('ROCKETCHAT_WEBHOOK_URL')
        
        # Rate limiting
        self.last_sent = {}
        self.min_interval = 5  # seconds between similar alerts
        
    def _should_send_alert(self, alert_key: str) -> bool:
        """Check if we should send an alert based on rate limiting"""
        now = time.time()
        if alert_key in self.last_sent:
            if now - self.last_sent[alert_key] < self.min_interval:
                return False
        self.last_sent[alert_key] = now
        return True
    
    def _format_slack_message(self, alert: Alert) -> Dict:
        """Format alert for Slack"""
        color_map = {
            AlertLevel.INFO: "#36a64f",
            AlertLevel.WARNING: "#ff9500",
            AlertLevel.ERROR: "#ff0000",
            AlertLevel.CRITICAL: "#8b0000"
        }
        
        attachment = {
            "color": color_map[alert.level],
            "title": alert.title,
            "text": alert.message,
            "timestamp": int(datetime.fromisoformat(alert.timestamp).timestamp()),
            "fields": [
                {
                    "title": "Source",
                    "value": alert.source,
                    "short": True
                },
                {
                    "title": "Level",
                    "value": alert.level.value.upper(),
                    "short": True
                }
            ]
        }
        
        if alert.details:
            for key, value in alert.details.items():
                attachment["fields"].append({
                    "title": str(key),
                    "value": str(value),
                    "short": True
                })
        
        if alert.actions:
            attachment["actions"] = alert.actions
            
        return {"attachments": [attachment]}
    
    def _format_teams_message(self, alert: Alert) -> Dict:
        """Format alert for Microsoft Teams"""
        color_map = {
            AlertLevel.INFO: "00FF00",
            AlertLevel.WARNING: "FFA500",
            AlertLevel.ERROR: "FF0000",
            AlertLevel.CRITICAL: "8B0000"
        }
        
        return {
            "@type": "MessageCard",
            "@context": "http://schema.org/extensions",
            "summary": alert.title,
            "themeColor": color_map[alert.level],
            "sections": [{
                "activityTitle": alert.title,
                "activitySubtitle": f"Source: {alert.source} | Level: {alert.level.value.upper()}",
                "text": alert.message,
                "markdown": True
            }]
        }
    
    def _format_discord_message(self, alert: Alert) -> Dict:
        """Format alert for Discord"""
        color_map = {
            AlertLevel.INFO: 0x36a64f,
            AlertLevel.WARNING: 0xff9500,
            AlertLevel.ERROR: 0xff0000,
            AlertLevel.CRITICAL: 0x8b0000
        }
        
        embed = {
            "title": alert.title,
            "description": alert.message,
            "color": color_map[alert.level],
            "timestamp": alert.timestamp,
            "fields": [
                {
                    "name": "Source",
                    "value": alert.source,
                    "inline": True
                },
                {
                    "name": "Level",
                    "value": alert.level.value.upper(),
                    "inline": True
                }
            ]
        }
        
        if alert.details:
            for key, value in alert.details.items():
                embed["fields"].append({
                    "name": str(key),
                    "value": str(value),
                    "inline": True
                })
        
        return {"embeds": [embed]}
    
    def _format_rocketchat_message(self, alert: Alert) -> Dict:
        """Format alert for Rocket.Chat"""
        color_map = {
            AlertLevel.INFO: "#36a64f",
            AlertLevel.WARNING: "#ff9500",
            AlertLevel.ERROR: "#ff0000",
            AlertLevel.CRITICAL: "#8b0000"
        }
        
        attachment = {
            "color": color_map[alert.level],
            "title": alert.title,
            "text": alert.message,
            "ts": int(datetime.fromisoformat(alert.timestamp).timestamp()),
            "fields": [
                {
                    "title": "Source",
                    "value": alert.source,
                    "short": True
                },
                {
                    "title": "Level",
                    "value": alert.level.value.upper(),
                    "short": True
                }
            ]
        }
        
        if alert.details:
            for key, value in alert.details.items():
                attachment["fields"].append({
                    "title": str(key),
                    "value": str(value),
                    "short": True
                })
        
        return {"attachments": [attachment]}
    
    def send_alert(self, alert: Alert, platforms: List[ChatPlatform] = None) -> bool:
        """
        Send alert to specified chat platforms
        
        Args:
            alert: Alert object to send
            platforms: List of ChatPlatform enums, defaults to all configured
            
        Returns:
            bool: True if at least one platform received the alert
        """
        if platforms is None:
            platforms = []
            if self.slack_webhook:
                platforms.append(ChatPlatform.SLACK)
            if self.teams_webhook:
                platforms.append(ChatPlatform.TEAMS)
            if self.discord_webhook:
                platforms.append(ChatPlatform.DISCORD)
            if self.rocketchat_webhook:
                platforms.append(ChatPlatform.ROCKETCHAT)
        
        # Create alert key for rate limiting
        alert_key = f"{alert.title}:{alert.source}:{alert.level.value}"
        
        if not self._should_send_alert(alert_key):
            logger.info(f"Rate limiting alert: {alert.title}")
            return False
        
        success = False
        
        for platform in platforms:
            try:
                if platform == ChatPlatform.SLACK and self.slack_webhook:
                    payload = self._format_slack_message(alert)
                    response = requests.post(self.slack_webhook, json=payload, timeout=10)
                    response.raise_for_status()
                    logger.info(f"Alert sent to Slack: {alert.title}")
                    success = True
                    
                elif platform == ChatPlatform.TEAMS and self.teams_webhook:
                    payload = self._format_teams_message(alert)
                    response = requests.post(self.teams_webhook, json=payload, timeout=10)
                    response.raise_for_status()
                    logger.info(f"Alert sent to Teams: {alert.title}")
                    success = True
                    
                elif platform == ChatPlatform.DISCORD and self.discord_webhook:
                    payload = self._format_discord_message(alert)
                    response = requests.post(self.discord_webhook, json=payload, timeout=10)
                    response.raise_for_status()
                    logger.info(f"Alert sent to Discord: {alert.title}")
                    success = True
                    
                elif platform == ChatPlatform.ROCKETCHAT and self.rocketchat_webhook:
                    payload = self._format_rocketchat_message(alert)
                    response = requests.post(self.rocketchat_webhook, json=payload, timeout=10)
                    response.raise_for_status()
                    logger.info(f"Alert sent to Rocket.Chat: {alert.title}")
                    success = True
                    
            except Exception as e:
                logger.error(f"Failed to send alert to {platform.value}: {str(e)}")
        
        return success
    
    def send_security_alert(self, title: str, message: str, level: AlertLevel, 
                          source: str, details: Dict = None) -> bool:
        """Convenience method for sending security alerts"""
        alert = Alert(
            title=title,
            message=message,
            level=level,
            timestamp=datetime.utcnow().isoformat() + "Z",
            source=source,
            details=details
        )
        return self.send_alert(alert)

# Example usage
if __name__ == "__main__":
    # Example: Send a security alert
    bot = ChatOpsAlertBot()
    
    alert = Alert(
        title="High Severity Vulnerability Detected",
        message="A critical vulnerability (CVE-2023-1234) was found in the nginx container image",
        level=AlertLevel.CRITICAL,
        timestamp=datetime.utcnow().isoformat() + "Z",
        source="Container Security Scanner",
        details={
            "CVE": "CVE-2023-1234",
            "Severity": "Critical",
            "Package": "nginx",
            "Version": "1.25.0",
            "FixedIn": "1.25.1"
        }
    )
    
    bot.send_alert(alert)