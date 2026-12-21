// Called only from a Copy button. Never read back the clipboard to verify a write.
export async function copyText(text: string, write: (text: string) => Promise<void> = value => navigator.clipboard.writeText(value)): Promise<boolean> {
  try {
    await write(text);
    return true;
  } catch {
    return false;
  }
}
