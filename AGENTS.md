# Repository instructions

- Use the EA ForexLab GitHub profile for repository operations. Verify `gh api user --jq .login` through the local EA ForexLab wrapper before writes. Keep authentication, terminal profiles and private intake files outside Git.
- Write research in English and distinguish observations, assumptions and conclusions. Cite the exact report, code revision and parameter set used. Record missing fields as unavailable.
- Use the experiment metadata schema, preserve run labels, and update the catalog with the same review. Keep inputs that cannot be redistributed in private storage.
- Submit code and research only through the owner-approved publication process. Owner approval binds the exact package and permitted files. Treat existing commercial projects and proprietary logic as outside the publication scope.
- Keep workflow permissions read-only by default. Use synthetic fixtures for implementation tests and label them as synthetic.
