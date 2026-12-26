#!/usr/bin/env node
/**
 * Template Generator for Exprsn Services
 * Generates EJS templates for Timeline, Nexus, and Workflow services
 */

const fs = require('fs');
const path = require('path');

const templates = {
  timeline: {
    feed: `<!DOCTYPE html>
<html lang="en" data-bs-theme="light">
<head>
    <meta charset="UTF-8">
    <meta name="viewport" content="width=device-width, initial-scale=1.0">
    <title><%= title %> | Exprsn Timeline</title>
    <link href="https://cdn.jsdelivr.net/npm/bootstrap@5.3.2/dist/css/bootstrap.min.css" rel="stylesheet">
    <link href="https://cdn.jsdelivr.net/npm/bootstrap-icons@1.11.3/font/bootstrap-icons.min.css" rel="stylesheet">
    <%- include('partials/styles') %>
</head>
<body>
    <a href="#main-content" class="skip-link">Skip to main content</a>
    <%- include('partials/nav') %>
    <main id="main-content">
        <div class="container">
            <h1 class="mb-4"><i class="bi bi-collection me-2"></i><%= title %></h1>
            <div class="alert alert-info">Feed page - Connect to /api/timeline/feed endpoint</div>
        </div>
    </main>
    <%- include('partials/footer') %>
    <script src="https://cdn.jsdelivr.net/npm/bootstrap@5.3.2/dist/js/bootstrap.bundle.min.js"></script>
    <script src="https://cdn.socket.io/4.7.5/socket.io.min.js"></script>
    <%- include('partials/scripts') %>
</body>
</html>`,
    posts: `<!DOCTYPE html>
<html lang="en" data-bs-theme="light">
<head>
    <meta charset="UTF-8">
    <meta name="viewport" content="width=device-width, initial-scale=1.0">
    <title><%= title %> | Exprsn Timeline</title>
    <link href="https://cdn.jsdelivr.net/npm/bootstrap@5.3.2/dist/css/bootstrap.min.css" rel="stylesheet">
    <link href="https://cdn.jsdelivr.net/npm/bootstrap-icons@1.11.3/font/bootstrap-icons.min.css" rel="stylesheet">
    <%- include('partials/styles') %>
</head>
<body>
    <a href="#main-content" class="skip-link">Skip to main content</a>
    <%- include('partials/nav') %>
    <main id="main-content">
        <div class="container">
            <h1 class="mb-4"><i class="bi bi-file-text me-2"></i><%= title %></h1>
            <div class="row g-4 mb-4">
                <div class="col-md-3"><div class="stat-card">
                    <div class="stat-value"><%= stats.totalPosts %></div>
                    <div class="stat-label">Total</div>
                </div></div>
                <div class="col-md-3"><div class="stat-card">
                    <div class="stat-value"><%= stats.publishedPosts %></div>
                    <div class="stat-label">Published</div>
                </div></div>
                <div class="col-md-3"><div class="stat-card">
                    <div class="stat-value"><%= stats.draftPosts %></div>
                    <div class="stat-label">Drafts</div>
                </div></div>
                <div class="col-md-3"><div class="stat-card">
                    <div class="stat-value"><%= stats.scheduledPosts %></div>
                    <div class="stat-label">Scheduled</div>
                </div></div>
            </div>
            <div class="alert alert-info">Posts list - <%= posts.length %> posts found</div>
        </div>
    </main>
    <%- include('partials/footer') %>
    <script src="https://cdn.jsdelivr.net/npm/bootstrap@5.3.2/dist/js/bootstrap.bundle.min.js"></script>
    <script src="https://cdn.socket.io/4.7.5/socket.io.min.js"></script>
    <%- include('partials/scripts') %>
</body>
</html>`,
    lists: `<!DOCTYPE html>
<html lang="en" data-bs-theme="light">
<head>
    <meta charset="UTF-8">
    <meta name="viewport" content="width=device-width, initial-scale=1.0">
    <title><%= title %> | Exprsn Timeline</title>
    <link href="https://cdn.jsdelivr.net/npm/bootstrap@5.3.2/dist/css/bootstrap.min.css" rel="stylesheet">
    <link href="https://cdn.jsdelivr.net/npm/bootstrap-icons@1.11.3/font/bootstrap-icons.min.css" rel="stylesheet">
    <%- include('partials/styles') %>
</head>
<body>
    <a href="#main-content" class="skip-link">Skip to main content</a>
    <%- include('partials/nav') %>
    <main id="main-content">
        <div class="container">
            <h1 class="mb-4"><i class="bi bi-list-ul me-2"></i><%= title %></h1>
            <div class="alert alert-info">Lists - <%= lists.length %> lists found</div>
        </div>
    </main>
    <%- include('partials/footer') %>
    <script src="https://cdn.jsdelivr.net/npm/bootstrap@5.3.2/dist/js/bootstrap.bundle.min.js"></script>
    <script src="https://cdn.socket.io/4.7.5/socket.io.min.js"></script>
    <%- include('partials/scripts') %>
</body>
</html>`,
    search: `<!DOCTYPE html>
<html lang="en" data-bs-theme="light">
<head>
    <meta charset="UTF-8">
    <meta name="viewport" content="width=device-width, initial-scale=1.0">
    <title><%= title %> | Exprsn Timeline</title>
    <link href="https://cdn.jsdelivr.net/npm/bootstrap@5.3.2/dist/css/bootstrap.min.css" rel="stylesheet">
    <link href="https://cdn.jsdelivr.net/npm/bootstrap-icons@1.11.3/font/bootstrap-icons.min.css" rel="stylesheet">
    <%- include('partials/styles') %>
</head>
<body>
    <a href="#main-content" class="skip-link">Skip to main content</a>
    <%- include('partials/nav') %>
    <main id="main-content">
        <div class="container">
            <h1 class="mb-4"><i class="bi bi-search me-2"></i><%= title %></h1>
            <form action="/search" method="GET" class="mb-4">
                <input type="text" name="q" class="form-control form-control-lg" placeholder="Search..." value="<%= query %>">
            </form>
            <div class="alert alert-info">Search for: <%= query || 'Enter a query' %></div>
        </div>
    </main>
    <%- include('partials/footer') %>
    <script src="https://cdn.jsdelivr.net/npm/bootstrap@5.3.2/dist/js/bootstrap.bundle.min.js"></script>
    <script src="https://cdn.socket.io/4.7.5/socket.io.min.js"></script>
    <%- include('partials/scripts') %>
</body>
</html>`
  }
};

// Create template files
Object.keys(templates).forEach(service => {
  const serviceTemplates = templates[service];
  const serviceDir = path.join(__dirname, '..', 'legacy', `exprsn-${service}`, 'views');

  Object.keys(serviceTemplates).forEach(template => {
    const filePath = path.join(serviceDir, `${template}.ejs`);
    const content = serviceTemplates[template];

    fs.writeFileSync(filePath, content, 'utf8');
    console.log(`✓ Created ${service}/${template}.ejs`);
  });
});

console.log('\n✓ All templates generated successfully!');
console.log('Run this script with: node scripts/generate-templates.js');
