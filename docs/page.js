const choices = document.querySelector('.choices');
const examples = choices.querySelectorAll('button');
const theme = document.querySelector('#theme');
const feedback = document.querySelector('#feedback');
let clearMessage;

function choose(active) {
  feedback.textContent = '';
  for (const button of examples) {
    const selected = button === active;
    button.setAttribute('aria-pressed', String(selected));
    document.getElementById(button.getAttribute('aria-controls')).hidden = !selected;
  }
}

for (const button of examples) {
  button.addEventListener('click', () => choose(button));
}
choose(examples[0]);
choices.hidden = false;

function appearance(dark) {
  document.documentElement.classList.toggle('dark', dark);
  theme.setAttribute('aria-pressed', String(dark));
  theme.querySelector('use').setAttribute('href', dark ? '#sun' : '#moon');
  for (const link of document.querySelectorAll('.screen')) {
    const image = link.querySelector('img');
    const light = image.getAttribute('src').replace('-dark.webp', '.webp');
    const source = dark ? light.replace('.webp', '-dark.webp') : light;
    link.href = source;
    image.src = source;
  }
}

appearance(window.matchMedia('(prefers-color-scheme: dark)').matches);
theme.addEventListener('click', () => appearance(!document.documentElement.classList.contains('dark')));
theme.hidden = false;

async function getExample(url) {
  const response = await fetch(url);
  if (!response.ok) throw new Error('Sample unavailable');
  return new Blob([await response.text()], { type: 'text/plain' });
}

if (navigator.clipboard?.write && window.ClipboardItem) {
  for (const row of document.querySelectorAll('.files')) {
    const link = row.querySelector('a[href$=".md"]');
    const button = document.createElement('button');
    button.type = 'button';
    button.innerHTML = '<svg aria-hidden="true"><use href="#copy"/></svg>Copy Markdown';
    button.addEventListener('click', async () => {
      try {
        const item = new ClipboardItem({ 'text/plain': getExample(link.href) });
        await navigator.clipboard.write([item]);
        feedback.textContent = 'Markdown copied.';
      } catch {
        feedback.textContent = 'Couldn’t copy. Use the Markdown download instead.';
      }
      clearTimeout(clearMessage);
      clearMessage = setTimeout(() => { feedback.textContent = ''; }, 3500);
    });
    row.append(button);
  }
}
