// Uses current host locally; later on AWS S3, replace with your API Gateway URL
const API_BASE_URL = "https://sy2lx0evv5.execute-api.ap-south-1.amazonaws.com";
const API_KEY = "interview-secret-key";

const authHeaders = {
  "Content-Type": "application/json",
  "X-API-Key": API_KEY,
};

function showError(msg) {
  document.getElementById("error-box").textContent = msg || "";
}

function escapeHtml(text) {
  const div = document.createElement("div");
  div.textContent = text;
  return div.innerHTML;
}

// READ: Fetch all tasks from FastAPI
async function loadTasks() {
  try {
    const res = await fetch(`${API_BASE_URL}/api/v1/tasks/`, { headers: authHeaders });
    if (!res.ok) throw new Error(`HTTP ${res.status}`);

    const podName = res.headers.get("X-Served-By-Container") || "AWS Cloud";
    document.getElementById("server-info").textContent = `Served by Pod/Container: ${podName}`;

    const tasks = await res.json();
    const list = document.getElementById("task-list");
    list.innerHTML = "";

    tasks.forEach((task) => {
      const li = document.createElement("li");
      li.innerHTML = `
        <div class="task-left" onclick="toggleTask(${task.id}, ${!task.completed})">
          <input type="checkbox" ${task.completed ? "checked" : ""} />
          <span class="${task.completed ? "done" : ""}">${escapeHtml(task.title)}</span>
        </div>
        <div class="actions">
          <button class="btn-edit" onclick="editTask(${task.id}, '${escapeHtml(task.title)}')">Edit</button>
          <button class="btn-del" onclick="deleteTask(${task.id})">Delete</button>
        </div>
      `;
      list.appendChild(li);
    });
    showError("");
  } catch (err) {
    showError("Failed to load tasks. Check API connection or rate limit.");
  }
}

// CREATE: Add a new task
document.getElementById("todo-form").addEventListener("submit", async (e) => {
  e.preventDefault();
  const input = document.getElementById("task-title");
  const res = await fetch(`${API_BASE_URL}/api/v1/tasks/`, {
    method: "POST",
    headers: authHeaders,
    body: JSON.stringify({ title: input.value.trim() }),
  });

  if (res.ok) {
    input.value = "";
    loadTasks();
  } else {
    showError(`Error creating task (HTTP ${res.status})`);
  }
});

// UPDATE (Toggle Checkbox)
async function toggleTask(id, completed) {
  await fetch(`${API_BASE_URL}/api/v1/tasks/${id}`, {
    method: "PATCH",
    headers: authHeaders,
    body: JSON.stringify({ completed }),
  });
  loadTasks();
}

// UPDATE (Edit Title)
async function editTask(id, currentTitle) {
  const newTitle = prompt("Update task title:", currentTitle);
  if (!newTitle || newTitle.trim().length < 2 || newTitle.trim() === currentTitle) return;

  await fetch(`${API_BASE_URL}/api/v1/tasks/${id}`, {
    method: "PATCH",
    headers: authHeaders,
    body: JSON.stringify({ title: newTitle.trim() }),
  });
  loadTasks();
}

// DELETE
async function deleteTask(id) {
  await fetch(`${API_BASE_URL}/api/v1/tasks/${id}`, {
    method: "DELETE",
    headers: authHeaders,
  });
  loadTasks();
}

// Initial load
loadTasks();
