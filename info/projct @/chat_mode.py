"""
Text-based chat interface for Itheris
Replaces voice with fast keyboard input/output
"""

import sys
from typing import Optional, Callable

class ChatMode:
    """Simple text-based chat interface"""
    
    def __init__(self, prompt: str = "You: "):
        self.prompt = prompt
        self.running = True
        
    def print_assistant(self, text: str):
        """Print assistant response with formatting"""
        print(f"\nItheris: {text}\n")
        
    def print_system(self, text: str):
        """Print system messages"""
        print(f"[SYSTEM] {text}")
        
    def print_error(self, text: str):
        """Print error messages"""
        print(f"[ERROR] {text}")
        
    def get_input(self) -> Optional[str]:
        """Get user input, return None on exit commands"""
        try:
            user_input = input(self.prompt).strip()
            
            # Check for exit commands
            if user_input.lower() in ['exit', 'quit', 'stop', 'shutdown', 'bye']:
                return None
                
            return user_input if user_input else self.get_input()
            
        except KeyboardInterrupt:
            print("\n")
            return None
        except EOFError:
            return None
            
    def display_welcome(self):
        """Display welcome message"""
        print("\n" + "="*60)
        print("  ITHERIS - AI Assistant with Digital Consciousness")
        print("="*60)
        print("\nCommands:")
        print("  /status  - Show system status")
        print("  /sim     - Show simulation stats")
        print("  /memory  - Show memory summary")
        print("  /tasks   - Manage tasks")
        print("  /help    - Show all commands")
        print("  exit     - Shutdown Itheris")
        print("\nType your message and press Enter to chat.")
        print("="*60 + "\n")
        
    def confirm(self, message: str) -> bool:
        """Ask for yes/no confirmation"""
        response = input(f"{message} (y/n): ").strip().lower()
        return response in ['y', 'yes']
        
    def select_option(self, options: list, prompt: str = "Select option: ") -> Optional[int]:
        """Display numbered options and get selection"""
        for i, option in enumerate(options, 1):
            print(f"  {i}. {option}")
        
        try:
            choice = input(prompt).strip()
            idx = int(choice) - 1
            if 0 <= idx < len(options):
                return idx
        except ValueError:
            pass
            
        return None
        
    def display_table(self, headers: list, rows: list):
        """Display data in table format"""
        # Calculate column widths
        col_widths = [len(h) for h in headers]
        for row in rows:
            for i, cell in enumerate(row):
                col_widths[i] = max(col_widths[i], len(str(cell)))
        
        # Print header
        header_line = " | ".join(h.ljust(w) for h, w in zip(headers, col_widths))
        print(header_line)
        print("-" * len(header_line))
        
        # Print rows
        for row in rows:
            row_line = " | ".join(str(cell).ljust(w) for cell, w in zip(row, col_widths))
            print(row_line)


class ProgressIndicator:
    """Show progress for long-running operations"""
    
    def __init__(self, message: str):
        self.message = message
        self.active = False
        
    def __enter__(self):
        self.active = True
        print(f"{self.message}...", end='', flush=True)
        return self
        
    def __exit__(self, *args):
        if self.active:
            print(" Done!")
        self.active = False
        
    def update(self, message: str):
        """Update progress message"""
        if self.active:
            print(f"\r{message}...", end='', flush=True)


# Convenience functions for quick usage
_chat = None

def init_chat():
    """Initialize global chat instance"""
    global _chat
    _chat = ChatMode()
    return _chat

def get_chat() -> ChatMode:
    """Get global chat instance"""
    global _chat
    if _chat is None:
        _chat = init_chat()
    return _chat

def speak(text: str):
    """Quick print assistant message"""
    get_chat().print_assistant(text)

def listen() -> Optional[str]:
    """Quick get user input"""
    return get_chat().get_input()

def system_msg(text: str):
    """Quick print system message"""
    get_chat().print_system(text)


if __name__ == "__main__":
    # Test the chat interface
    chat = ChatMode()
    chat.display_welcome()
    
    while True:
        user_input = chat.get_input()
        if user_input is None:
            chat.print_system("Goodbye!")
            break
            
        chat.print_assistant(f"You said: {user_input}")
