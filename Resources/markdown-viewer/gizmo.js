"use strict";
const markdown = new C11Markdown.MarkdownIt({ html: false, breaks: true });
markdown.use(C11Markdown.tasks);
markdown.disable("image"); // Never fetch external media while reading chat history.
const transcript = document.querySelector("main");

function element(tag, className) {
  const node = document.createElement(tag);
  if (className) node.className = className;
  return node;
}

function row() {
  const node = element("div", "row");
  node.append(element("div", "author"), element("div", "content"));
  return node;
}

function updateRow(node, author, text, literal = false) {
  node.hidden = text == null;
  if (node.firstChild.textContent !== author) node.firstChild.textContent = author;
  if (node.source === text && node.literal === literal) return;
  node.source = text;
  node.literal = literal;
  node.lastChild.classList.toggle("literal", literal);
  if (literal) node.lastChild.textContent = text ?? "";
  else node.lastChild.innerHTML = markdown.render(text ?? "");
}

function turn() {
  const node = element("article");
  const details = element("details");
  details.append(element("summary"), element("div"));
  details.steps = [];
  details.ontoggle = () => { if (details.open) renderSteps(details); };
  node.append(row(), element("div", "status"), details, row());
  return node;
}

function renderSteps(details) {
  const steps = details.lastChild;
  details.steps.forEach((step, i) => {
    updateRow(steps.children[i] ?? steps.appendChild(row()), step.author, step.text, step.literal);
  });
  if (details.partial) {
    updateRow(steps.children[details.steps.length] ?? steps.appendChild(row()), details.speaker ?? "Gizmo", details.partial);
  }
  while (steps.children.length > details.steps.length + Number(!!details.partial)) steps.lastChild.remove();
}

function updateTranscript(start, rows) {
  // Sample before layout changes. This handles initial history, streamed text,
  // and a reader returning to the bottom between two updates.
  const scroll = document.scrollingElement;
  const top = scroll.scrollTop;
  const follow = scroll.scrollHeight - scroll.clientHeight - top <= 2;
  for (const [offset, data] of rows.entries()) {
    const node = transcript.children[start + offset] ?? transcript.appendChild(turn());
    const [user, status, details, reply] = node.children;
    if (data.steps) {
      updateRow(user, data.source ?? "You", data.user);
      updateRow(reply, data.speaker ?? "Gizmo", data.reply);
      details.steps = data.steps;
    }
    details.speaker = data.speaker;
    details.partial = data.partial;
    const hasSteps = details.steps.length > 0 || !!data.partial;
    status.hidden = hasSteps || !data.label;
    details.hidden = !hasSteps;
    const label = hasSteps ? details.firstChild : status;
    if (label.textContent !== data.label) label.textContent = data.label;
    if (details.open) renderSteps(details);
  }
  while (transcript.children.length > start + rows.length) transcript.lastChild.remove();
  scroll.scrollTop = follow ? scroll.scrollHeight : top;
}
